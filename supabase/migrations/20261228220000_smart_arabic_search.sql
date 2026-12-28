-- Smart Arabic / English customer product search.
-- Additive and idempotent. Safe to run once in the Supabase SQL Editor.
-- Does not drop, delete, or truncate any table or row.
-- sync_direct.py upserts stay unchanged: search_norm is filled by trigger.

CREATE EXTENSION IF NOT EXISTS pg_trgm WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION public.normalize_arabic_search(input text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
PARALLEL SAFE
AS $fn$
DECLARE
  s text;
  collapsed text := '';
  ch text;
  prev text := '';
  i int;
BEGIN
  s := lower(coalesce(input, ''));
  s := translate(
    s,
    '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹',
    '01234567890123456789'
  );
  s := regexp_replace(
    s,
    '[\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06EDـ]',
    '',
    'g'
  );
  s := translate(s, 'أإآٱةىؤئ', 'ااااهيوي');
  s := regexp_replace(s, '[^0-9a-z\u0600-\u06FF]+', ' ', 'g');

  FOR i IN 1..char_length(s) LOOP
    ch := substr(s, i, 1);
    -- Collapse repeated letters only. Digits such as 500 and 1000 stay intact.
    IF ch = prev AND ch <> ' ' AND ch !~ '^[0-9]$' THEN
      CONTINUE;
    END IF;
    collapsed := collapsed || ch;
    prev := ch;
  END LOOP;

  RETURN btrim(regexp_replace(collapsed, '\s+', ' ', 'g'));
END;
$fn$;

CREATE OR REPLACE FUNCTION public.arabic_phonetic_key(input text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
AS $fn$
  SELECT translate(
    public.normalize_arabic_search(input),
    'طصضطذظ',
    'تسسدزز'
  );
$fn$;

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS search_norm text;

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS search_phonetic text;

CREATE OR REPLACE FUNCTION public.products_set_search_norm()
RETURNS trigger
LANGUAGE plpgsql
AS $fn$
BEGIN
  NEW.search_norm := public.normalize_arabic_search(
    concat_ws(
      ' ',
      NEW.name,
      NEW.barcode,
      NEW.category,
      NEW.sub_category,
      NEW.pos_item_ean
    )
  );
  NEW.search_phonetic := public.arabic_phonetic_key(NEW.search_norm);
  RETURN NEW;
END;
$fn$;

DO $trg$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger WHERE tgname = 'trg_products_search_norm'
  ) THEN
    CREATE TRIGGER trg_products_search_norm
    BEFORE INSERT OR UPDATE ON public.products
    FOR EACH ROW
    EXECUTE FUNCTION public.products_set_search_norm();
  END IF;
END
$trg$;

-- Backfill only rows the new column has not filled yet.
UPDATE public.products
SET search_norm = public.normalize_arabic_search(
  concat_ws(' ', name, barcode, category, sub_category, pos_item_ean)
)
WHERE search_norm IS NULL;

UPDATE public.products
SET search_phonetic = public.arabic_phonetic_key(search_norm)
WHERE search_phonetic IS NULL;

CREATE INDEX IF NOT EXISTS idx_products_search_norm_trgm
  ON public.products USING gin (search_norm extensions.gin_trgm_ops);

CREATE INDEX IF NOT EXISTS idx_products_search_phonetic_trgm
  ON public.products USING gin (search_phonetic extensions.gin_trgm_ops);

CREATE TABLE IF NOT EXISTS public.search_synonyms (
  id serial PRIMARY KEY,
  group_key text UNIQUE NOT NULL,
  terms text[] NOT NULL
);

ALTER TABLE public.search_synonyms ENABLE ROW LEVEL SECURITY;

DO $policy$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'search_synonyms'
      AND policyname = 'search_synonyms_public_select'
  ) THEN
    CREATE POLICY search_synonyms_public_select
      ON public.search_synonyms
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
END
$policy$;

GRANT SELECT ON TABLE public.search_synonyms TO anon, authenticated;

INSERT INTO public.search_synonyms (group_key, terms)
SELECT v.group_key, v.terms
FROM (
  VALUES
    ('taameya', ARRAY['طعمية','طعميه','فلافل']),
    ('milk', ARRAY['لبن','حليب','ميلك','milk']),
    ('bread', ARRAY['عيش','خبز','فينو','توست','كيزر','بلدي','bread']),
    ('roumi_cheese', ARRAY['جبنة رومي','جبنة تركي','رومي','تركي','جبنه رومي','جبنه تركي']),
    ('cheese', ARRAY['جبنة','جبن','تشيز','cheese']),
    ('chicken', ARRAY['فراخ','دجاج','تشيكن','بانيه','صدور','وراك','chicken']),
    ('meat', ARRAY['لحمة','لحم','بيف','كندوز','مفروم','beef','meat']),
    ('tomato', ARRAY['طماطم','قوطه','بوطه','صلصة','صلصه','tomato']),
    ('potato', ARRAY['بطاطس','بطاطا','بوم فريت','فارم فريتس','potato']),
    ('ghee', ARRAY['سمنة','سمن','مسلي','ghee']),
    ('butter', ARRAY['زبدة','زبد','باتر','butter']),
    ('rice', ARRAY['رز','ارز','rice']),
    ('pasta', ARRAY['مكرونة','معكرونة','باستا','اسباجتي','سباجتي','قلم','pasta']),
    ('chocolate', ARRAY['شوكولاتة','شيكولاتة','شكولاتة','شوكولاته','شيكولاته','شكولاته','شوكولا','chocolate']),
    ('biscuit', ARRAY['بسكوت','بسكويت','كوكيز','ويفر','biscuit','cookies']),
    ('water', ARRAY['مية','مياه','ماء','ميه','water']),
    ('juice', ARRAY['عصير','جوس','نكتار','juice']),
    ('soda', ARRAY['حاجة ساقعة','مياه غازية','صودا','كولا','بيبسي','كوكاكولا','soda','cola']),
    ('coffee', ARRAY['قهوة','بن','نسكافيه','نيسكافيه','كوفي','اسبريسو','coffee','nescafe']),
    ('tea', ARRAY['شاي','شاهي','تي','tea']),
    ('sugar', ARRAY['سكر','شوجر','sugar']),
    ('flour', ARRAY['دقيق','طحين','flour']),
    ('eggs', ARRAY['بيض','بيضة','eggs']),
    ('yogurt', ARRAY['زبادي','يوغرت','رايب','yogurt']),
    ('cream', ARRAY['قشطة','قشطه','كريم','كريمة']),
    ('tuna', ARRAY['تونة','تونا','tuna']),
    ('sausage', ARRAY['سجق','سدق','نقانق','سوسيس','هوت دوج','فرانكفورتر','sausage','hotdog']),
    ('luncheon', ARRAY['لانشون','مرتديلا','بيفي','luncheon']),
    ('shrimp', ARRAY['جمبري','روبيان','shrimp']),
    ('calamari', ARRAY['سبيط','كاليماري','حبار','calamari']),
    ('okra', ARRAY['بامية','باميه','باميا']),
    ('molokhia', ARRAY['ملوخية','ملوخيه','ملوخيا']),
    ('peas', ARRAY['بسلة','بازلاء','بسله']),
    ('eggplant', ARRAY['باذنجان','بتنجان','بدنجان']),
    ('garlic', ARRAY['توم','ثوم','garlic']),
    ('orange', ARRAY['برتقال','برتقان','orange']),
    ('mandarin', ARRAY['يوسفي','استفندي','يوسفندي']),
    ('mango', ARRAY['مانجو','مانجا','مانجه','mango']),
    ('strawberry', ARRAY['فراولة','فراوله','strawberry']),
    ('watermelon', ARRAY['بطيخ','لب خشابي','watermelon']),
    ('nuts', ARRAY['لب','تسالي','مكسرات']),
    ('ketchup', ARRAY['كاتشب','كتشب','ketchup']),
    ('mayo', ARRAY['مايونيز','مايوناز','مايو','mayo','mayonnaise']),
    ('mustard', ARRAY['مستردة','خردل','mustard']),
    ('chips', ARRAY['شيبسي','شيبس','سناكس','مقرمشات','chips','chipsy']),
    ('noodles', ARRAY['اندومي','نودلز','شعرية سريعة','شعيرية','indomie','noodles']),
    ('honey', ARRAY['عسل','هاني','honey']),
    ('jam', ARRAY['مربى','مربي','مربة','jam']),
    ('halawa', ARRAY['حلاوة','طحينية','طحينة','halawa','tahina']),
    ('tissue', ARRAY['مناديل','كلينكس','فاين','تيشو','ورق تواليت','تواليت','مطبخ','tissue']),
    ('diapers', ARRAY['بامبرز','حفاضات','حفاض','حفاضة','بامبرس','دايبرز','مولفيكس','بيبي جوي','pampers','diapers']),
    ('dishwash', ARRAY['صابون مواعين','سائل اطباق','سائل مواعين','بريل','فيري','فيبا','dishwashing','pril','fairy']),
    ('detergent', ARRAY['مسحوق غسيل','مسحوق','صابون غسيل','جل غسيل','اريال','برسيل','تايد','اوكسي','detergent','ariel','persil']),
    ('clorox', ARRAY['كلور','كلوركس','مبيض','clorox']),
    ('toothpaste', ARRAY['معجون اسنان','سيجنال','كولجيت','كلوس اب','سنسوداين','toothpaste']),
    ('shampoo', ARRAY['شامبو','شامبو شعر','بلسم','shampoo']),
    ('shower', ARRAY['شاور جل','غسول جسم','صابون استحمام','shower gel']),
    ('pads', ARRAY['فوط صحية','اولويز','برايفت','سوفي','always','pads']),
    ('insect', ARRAY['مبيد حشري','بيروسول','ريد','بف باف','ناموس','صراصير','raid']),
    ('freshener', ARRAY['معطر جو','فريدا','جليد','ايرويك','freshener']),
    ('foil', ARRAY['ورق فويل','الومنيوم','سلوفان','استرتش','foil']),
    ('trash_bags', ARRAY['اكياس قمامة','اكياس زبالة','شنط زبالة']),
    ('lavieille', ARRAY['لافييل','لافيل','la vieille','lavieille','lavelle','la ville']),
    ('lavache', ARRAY['لافاش كيري','البقرة الضاحكة','لا فاش كيري','la vache qui rit']),
    ('nestle', ARRAY['نستله','نستلة','نيستله','nestle']),
    ('juhayna', ARRAY['جهينة','جهينه','جوهينة','juhayna']),
    ('almarai', ARRAY['المراعي','مراعي','almarai']),
    ('domty', ARRAY['دومتي','دومتى','domty']),
    ('obour', ARRAY['عبور لاند','عبورلاند','obour land']),
    ('president', ARRAY['بريزيدن','بريزيدون','برزيدن','president']),
    ('kiri', ARRAY['كيري','كيرى','kiri']),
    ('nutella', ARRAY['نوتيلا','نوتيللا','nutella']),
    ('oreo', ARRAY['اوريو','oreo']),
    ('cadbury', ARRAY['كادبوري','كادبورى','cadbury']),
    ('galaxy', ARRAY['جالاكسي','جالاكسى','جلاكسي','galaxy']),
    ('kitkat', ARRAY['كيت كات','كيتكات','kitkat']),
    ('lipton', ARRAY['ليبتون','لبتون','lipton']),
    ('elarosa', ARRAY['العروسة','شاي العروسة','elarosa']),
    ('halwani', ARRAY['حلواني','حلوانى','halwani']),
    ('atyab', ARRAY['اطياب','atyab']),
    ('koki', ARRAY['كوكي','كوكى','koki']),
    ('crystal', ARRAY['كريستال','كرستال','crystal']),
    ('afia', ARRAY['عافية','عافيه','afia']),
    ('fern', ARRAY['فيرن','فرن','fern']),
    ('rawabi', ARRAY['روابي','روابى','rawabi']),
    ('regina', ARRAY['ريجينا','رجينا','regina']),
    ('elmaleka', ARRAY['الملكة','ملكه','elmaleka']),
    ('quality', ARRAY['كواليتي','كواليتى','quality']),
    ('diamond', ARRAY['دايموند','ديموند','diamond']),
    ('imtenan', ARRAY['امتنان','امتانان','imtenan']),
    ('pepsi', ARRAY['بيبسي','ببسي','pepsi']),
    ('cocacola', ARRAY['كوكاكولا','كوكا كولا','كولا','cocacola','coca cola']),
    ('schweppes', ARRAY['شويبس','شويبز','schweppes']),
    ('fanta', ARRAY['فانتا','fanta']),
    ('sprite', ARRAY['سبرايت','سفن اب','سفن','sprite','7up']),
    ('dettol', ARRAY['ديتول','dettol']),
    ('downy', ARRAY['داوني','downy']),
    ('comfort', ARRAY['كومفورت','comfort']),
    ('dove', ARRAY['دوف','dove']),
    ('lux', ARRAY['لوكس','lux']),
    ('nivea', ARRAY['نيفيا','nivea'])
) AS v(group_key, terms)
ON CONFLICT (group_key) DO NOTHING;

-- Store normalized synonym terms so phrase and token lookup stay consistent.
UPDATE public.search_synonyms s
SET terms = ARRAY(
  SELECT DISTINCT public.normalize_arabic_search(term)
  FROM unnest(s.terms) AS term
  WHERE public.normalize_arabic_search(term) <> ''
)
WHERE EXISTS (
  SELECT 1
  FROM unnest(s.terms) AS term
  WHERE term IS DISTINCT FROM public.normalize_arabic_search(term)
);

CREATE OR REPLACE FUNCTION public.search_products_smart(
  p_query text,
  p_limit integer DEFAULT 40,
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
  q_norm text;
  q_phon text;
  tokens text[];
  lim integer := greatest(1, least(coalesce(p_limit, 40), 80));
  off integer := greatest(coalesce(p_offset, 0), 0);
  strong_hits integer := 0;
BEGIN
  IF q_raw = '' THEN
    RETURN;
  END IF;

  q_norm := public.normalize_arabic_search(q_raw);
  IF q_norm = '' THEN
    RETURN;
  END IF;
  q_phon := public.arabic_phonetic_key(q_norm);
  tokens := regexp_split_to_array(q_norm, '\s+');

  PERFORM set_config('pg_trgm.word_similarity_threshold', '0.34', true);

  SELECT count(*) INTO strong_hits
  FROM public.products p
  WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
    AND coalesce(p.stock_quantity, 0) > 0
    AND (
      lower(coalesce(p.barcode, '')) = lower(q_raw)
      OR coalesce(p.search_norm, '') LIKE '%' || q_norm || '%'
    );

  RETURN QUERY
  WITH synonym_terms AS (
    SELECT DISTINCT term
    FROM public.search_synonyms s
    CROSS JOIN LATERAL unnest(s.terms) AS term
    WHERE q_norm = term
       OR q_norm LIKE '%' || term || '%'
       OR term = ANY (tokens)
  ),
  scored AS (
    SELECT
      p,
      CASE
        WHEN lower(coalesce(p.barcode, '')) = lower(q_raw) THEN 120
        WHEN coalesce(p.search_norm, '') = q_norm THEN 115
        WHEN coalesce(p.search_norm, '') LIKE q_norm || '%' THEN 110
        WHEN coalesce(p.search_norm, '') LIKE '%' || q_norm || '%' THEN 100
        WHEN (
          SELECT bool_and(
            coalesce(p.search_norm, '') LIKE '%' || tok || '%'
            OR EXISTS (
              SELECT 1
              FROM public.search_synonyms s
              WHERE tok = ANY (s.terms)
                AND EXISTS (
                  SELECT 1
                  FROM unnest(s.terms) AS syn
                  WHERE coalesce(p.search_norm, '') LIKE '%' || syn || '%'
                )
            )
          )
          FROM unnest(tokens) AS tok
        ) THEN 85
        WHEN EXISTS (
          SELECT 1
          FROM synonym_terms st
          WHERE coalesce(p.search_norm, '') LIKE '%' || st.term || '%'
        ) THEN 75
        WHEN extensions.word_similarity(q_norm, coalesce(p.search_norm, '')) >= 0.34
          THEN 35 + (extensions.word_similarity(q_norm, coalesce(p.search_norm, '')) * 33)
        WHEN strong_hits < 6
          AND (
            coalesce(p.search_phonetic, '') LIKE '%' || q_phon || '%'
            OR extensions.word_similarity(q_phon, coalesce(p.search_phonetic, '')) >= 0.34
          )
          THEN 40
        ELSE 0
      END AS score
    FROM public.products p
    WHERE (NOT p_only_active OR p.is_active IS DISTINCT FROM false)
      AND coalesce(p.stock_quantity, 0) > 0
      AND (
        lower(coalesce(p.barcode, '')) = lower(q_raw)
        OR coalesce(p.search_norm, '') LIKE '%' || q_norm || '%'
        OR q_norm <% coalesce(p.search_norm, '')
        OR EXISTS (
          SELECT 1 FROM synonym_terms st
          WHERE coalesce(p.search_norm, '') LIKE '%' || st.term || '%'
        )
        OR (
          SELECT bool_and(
            coalesce(p.search_norm, '') LIKE '%' || tok || '%'
            OR EXISTS (
              SELECT 1
              FROM public.search_synonyms s
              WHERE tok = ANY (s.terms)
                AND EXISTS (
                  SELECT 1 FROM unnest(s.terms) AS syn
                  WHERE coalesce(p.search_norm, '') LIKE '%' || syn || '%'
                )
            )
          )
          FROM unnest(tokens) AS tok
        )
        OR (
          strong_hits < 6
          AND (
            q_phon <% coalesce(p.search_phonetic, '')
            OR coalesce(p.search_phonetic, '') LIKE '%' || q_phon || '%'
          )
        )
      )
  )
  SELECT (scored.p).*
  FROM scored
  WHERE scored.score > 0
  ORDER BY
    scored.score DESC,
    (coalesce((scored.p).stock_quantity, 0) > 0) DESC,
    (
      (scored.p).discount_price IS NOT NULL
      AND (scored.p).discount_price < (scored.p).price
    ) DESC,
    (scored.p).name ASC
  LIMIT lim
  OFFSET off;
END;
$fn$;

GRANT EXECUTE ON FUNCTION public.normalize_arabic_search(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.arabic_phonetic_key(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.search_products_smart(text, integer, integer, boolean) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
