-- Speed up public.search_products_smart without changing match rules.
-- Additive and idempotent. Safe to run once in the Supabase SQL Editor.
-- Does not drop, delete, or truncate any table or row.
-- products.subcategory is the live column name (not sub_category).
-- sync_direct.py upserts stay unchanged: search_norm stays trigger-maintained.

CREATE INDEX IF NOT EXISTS idx_products_search_norm_trgm
  ON public.products USING gin (search_norm extensions.gin_trgm_ops);

CREATE INDEX IF NOT EXISTS idx_products_search_phonetic_trgm
  ON public.products USING gin (search_phonetic extensions.gin_trgm_ops);

CREATE INDEX IF NOT EXISTS idx_products_barcode_btree
  ON public.products (barcode);

CREATE INDEX IF NOT EXISTS idx_products_pos_item_ean_btree
  ON public.products (pos_item_ean);

-- Keep the existing trigger; replace only the function body so NEW.subcategory
-- is indexed into search_norm. Does not drop trg_products_search_norm.
CREATE OR REPLACE FUNCTION public.products_set_search_norm()
RETURNS trigger
LANGUAGE plpgsql
AS $fn$
DECLARE
  sub text;
BEGIN
  sub := coalesce(
    nullif(to_jsonb(NEW)->>'subcategory', ''),
    nullif(to_jsonb(NEW)->>'sub_category', '')
  );
  NEW.search_norm := public.normalize_arabic_search(
    concat_ws(
      ' ',
      NEW.name,
      NEW.barcode,
      NEW.category,
      sub,
      NEW.pos_item_ean
    )
  );
  NEW.search_phonetic := public.arabic_phonetic_key(NEW.search_norm);
  RETURN NEW;
END;
$fn$;

UPDATE public.products
SET search_norm = public.normalize_arabic_search(
  concat_ws(
    ' ',
    name,
    barcode,
    category,
    coalesce(
      nullif(to_jsonb(products)->>'subcategory', ''),
      nullif(to_jsonb(products)->>'sub_category', '')
    ),
    pos_item_ean
  )
)
WHERE search_norm IS NULL;

UPDATE public.products
SET search_phonetic = public.arabic_phonetic_key(search_norm)
WHERE search_phonetic IS NULL;

-- Sibling terms for a normalized query or token, computed once per call.
CREATE OR REPLACE FUNCTION public.search_synonym_siblings(p_term text)
RETURNS text[]
LANGUAGE sql
STABLE
PARALLEL SAFE
SET search_path = public
AS $fn$
  SELECT coalesce(
    array_agg(DISTINCT sibling),
    '{}'::text[]
  )
  FROM public.search_synonyms s
  CROSS JOIN LATERAL unnest(s.terms) AS sibling
  WHERE p_term <> ''
    AND EXISTS (
      SELECT 1
      FROM unnest(s.terms) AS matched
      WHERE matched = p_term
    )
    AND sibling <> ''
    AND sibling <> p_term;
$fn$;

CREATE OR REPLACE FUNCTION public.search_products_smart(
  p_query text,
  p_limit integer DEFAULT 20,
  p_offset integer DEFAULT 0,
  p_only_active boolean DEFAULT true
)
RETURNS SETOF public.products
LANGUAGE plpgsql
STABLE
SET search_path = public, extensions
AS $fn$
DECLARE
  q_raw text := btrim(coalesce(p_query, ''));
  q_digits text;
  q_norm text;
  q_phon text;
  tokens text[];
  phrase_terms text[] := '{}';
  probe text;
  probe_terms text[] := '{}';
  lim integer := greatest(1, least(coalesce(p_limit, 20), 80));
  off integer := greatest(coalesce(p_offset, 0), 0);
  fast_ids uuid[] := '{}';
  fuzzy_ids uuid[] := '{}';
  hit_ids uuid[] := '{}';
  batch uuid[];
  fast_count integer := 0;
  term text;
BEGIN
  IF q_raw = '' THEN
    RETURN;
  END IF;

  q_digits := translate(q_raw, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  q_norm := public.normalize_arabic_search(q_raw);
  IF q_norm = '' THEN
    RETURN;
  END IF;
  q_phon := public.arabic_phonetic_key(q_norm);
  tokens := regexp_split_to_array(q_norm, '\s+');

  -- Step A: exact barcode / POS EAN. Digits only, length >= 4.
  IF q_digits ~ '^[0-9]{4,}$' THEN
    RETURN QUERY
    SELECT p.*
    FROM public.products p
    WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
      AND coalesce(p.stock_quantity, 0) > 0
      AND (
        p.barcode = q_digits
        OR p.barcode = q_raw
        OR p.pos_item_ean = q_digits
        OR p.pos_item_ean = q_raw
      )
    ORDER BY p.name ASC
    LIMIT lim
    OFFSET off;
    IF FOUND THEN
      RETURN;
    END IF;
  END IF;

  -- Expand synonyms once. Later predicates only test these small arrays.
  phrase_terms := public.search_synonym_siblings(q_norm);

  SELECT t
  INTO probe
  FROM unnest(tokens) AS t
  WHERE t <> ''
  ORDER BY char_length(t) DESC
  LIMIT 1;
  probe := coalesce(probe, q_norm);
  probe_terms := ARRAY[probe] || public.search_synonym_siblings(probe);

  -- Step B: each lookup is a separate indexable predicate.
  SELECT coalesce(array_agg(p.id), '{}')
  INTO batch
  FROM public.products p
  WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
    AND coalesce(p.stock_quantity, 0) > 0
    AND (
      lower(coalesce(p.barcode, '')) = lower(q_raw)
      OR lower(coalesce(p.pos_item_ean, '')) = lower(q_raw)
    );
  hit_ids := hit_ids || batch;

  SELECT coalesce(array_agg(p.id), '{}')
  INTO batch
  FROM public.products p
  WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
    AND coalesce(p.stock_quantity, 0) > 0
    AND coalesce(p.search_norm, '') LIKE '%' || q_norm || '%';
  hit_ids := hit_ids || batch;

  FOREACH term IN ARRAY phrase_terms LOOP
    IF char_length(term) < 2 THEN
      CONTINUE;
    END IF;
    SELECT coalesce(array_agg(p.id), '{}')
    INTO batch
    FROM public.products p
    WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
      AND coalesce(p.stock_quantity, 0) > 0
      AND coalesce(p.search_norm, '') LIKE '%' || term || '%';
    hit_ids := hit_ids || batch;
  END LOOP;

  IF cardinality(tokens) > 1 THEN
    -- Probe the longest token with one indexed LIKE per synonym, then keep
    -- rows whose other tokens (or those tokens' synonyms) also match.
    batch := '{}';
    FOREACH term IN ARRAY probe_terms LOOP
      IF char_length(term) < 2 THEN
        CONTINUE;
      END IF;
      SELECT coalesce(batch || coalesce(array_agg(p.id), '{}'), '{}')
      INTO batch
      FROM public.products p
      WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
        AND coalesce(p.stock_quantity, 0) > 0
        AND coalesce(p.search_norm, '') LIKE '%' || term || '%';
    END LOOP;

    SELECT coalesce(array_agg(p.id), '{}')
    INTO batch
    FROM public.products p
    WHERE p.id = ANY (batch)
      AND (
        SELECT bool_and(
          coalesce(p.search_norm, '') LIKE '%' || needed.tok || '%'
          OR EXISTS (
            SELECT 1
            FROM unnest(public.search_synonym_siblings(needed.tok)) AS alt(term)
            WHERE coalesce(p.search_norm, '') LIKE '%' || alt.term || '%'
          )
        )
        FROM unnest(tokens) AS needed(tok)
        WHERE needed.tok <> ''
      );
    hit_ids := hit_ids || batch;
  END IF;

  SELECT coalesce(array_agg(DISTINCT id), '{}')
  INTO hit_ids
  FROM unnest(hit_ids) AS id;

  SELECT coalesce(
    array_agg(scored.id ORDER BY scored.score DESC, scored.in_stock DESC, scored.on_offer DESC, scored.name ASC),
    '{}'
  )
  INTO fast_ids
  FROM (
    SELECT
      p.id,
      CASE
        WHEN lower(coalesce(p.barcode, '')) = lower(q_raw)
          OR lower(coalesce(p.pos_item_ean, '')) = lower(q_raw) THEN 120
        WHEN coalesce(p.search_norm, '') = q_norm THEN 115
        WHEN coalesce(p.search_norm, '') LIKE q_norm || '%' THEN 110
        WHEN coalesce(p.search_norm, '') LIKE '%' || q_norm || '%' THEN 100
        WHEN cardinality(tokens) > 1 THEN 85
        ELSE 75
      END AS score,
      (coalesce(p.stock_quantity, 0) > 0) AS in_stock,
      (
        p.discount_price IS NOT NULL
        AND p.discount_price < p.price
      ) AS on_offer,
      p.name
    FROM public.products p
    WHERE p.id = ANY (hit_ids)
  ) AS scored;

  fast_count := coalesce(cardinality(fast_ids), 0);

  -- Step C: trigram + phonetic fallback only when the fast path found < 8.
  IF fast_count < 8 THEN
    PERFORM set_config('pg_trgm.word_similarity_threshold', '0.34', true);

    WITH fuzzy_hits AS (
      SELECT p.id
      FROM public.products p
      WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
        AND coalesce(p.stock_quantity, 0) > 0
        AND (
          p.search_norm %> q_norm
          OR (
            cardinality(tokens) > 1
            AND (
              SELECT bool_and(p.search_norm %> needed.tok)
              FROM unnest(tokens) AS needed(tok)
              WHERE char_length(needed.tok) >= 3
            )
          )
        )
      UNION
      SELECT p.id
      FROM public.products p
      WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
        AND coalesce(p.stock_quantity, 0) > 0
        AND (
          coalesce(p.search_phonetic, '') LIKE '%' || q_phon || '%'
          OR p.search_phonetic %> q_phon
        )
    ),
    ranked_fuzzy AS (
      SELECT
        p.id,
        CASE
          WHEN extensions.word_similarity(q_norm, coalesce(p.search_norm, '')) >= 0.34
            THEN 35 + (extensions.word_similarity(q_norm, coalesce(p.search_norm, '')) * 33)
          ELSE 40
        END AS score,
        (coalesce(p.stock_quantity, 0) > 0) AS in_stock,
        (
          p.discount_price IS NOT NULL
          AND p.discount_price < p.price
        ) AS on_offer,
        p.name
      FROM fuzzy_hits f
      JOIN public.products p ON p.id = f.id
      WHERE NOT (p.id = ANY (fast_ids))
    )
    SELECT coalesce(array_agg(id ORDER BY score DESC, in_stock DESC, on_offer DESC, name ASC), '{}')
    INTO fuzzy_ids
    FROM ranked_fuzzy;
  END IF;

  RETURN QUERY
  SELECT p.*
  FROM unnest(fast_ids || fuzzy_ids) WITH ORDINALITY AS ranked(id, ord)
  JOIN public.products p ON p.id = ranked.id
  ORDER BY ranked.ord
  LIMIT lim
  OFFSET off;
END;
$fn$;

GRANT EXECUTE ON FUNCTION public.search_synonym_siblings(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.search_products_smart(text, integer, integer, boolean) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
