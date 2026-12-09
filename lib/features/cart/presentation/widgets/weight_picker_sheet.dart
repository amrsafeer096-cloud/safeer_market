import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/mobile_frame.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../home/domain/entities/product.dart';
import '../../domain/weight_options.dart';

/// Asks how many grams of a weight-based [product] to put in the cart.
/// Resolves to null when the sheet is dismissed.
///
/// Supports two-way Weight ↔ Price entry: typing a weight fills the price,
/// and typing a target EGP amount fills the weight (nearest whole gram).
///
/// When [fastAdminEntry] is true (تلقي الطلبات / تعديل الطلب), shows the
/// 4 admin quick-picks with the weight input always visible and focused —
/// no «تخصيص وزن» gate and no chip pre-selected by default.
Future<WeightSelection?> showWeightPickerSheet(
  BuildContext context, {
  required Product product,
  int? initialGrams,
  String? initialNotes,
  String? title,
  String Function(int grams)? labelFor,
  bool fastAdminEntry = false,
}) {
  return showModalBottomSheet<WeightSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.palette.surface,
    constraints: const BoxConstraints(maxWidth: MobileFrame.maxWidth),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: WeightPickerSheet(
        product: product,
        initialGrams: initialGrams,
        initialNotes: initialNotes,
        title: title,
        labelFor: labelFor,
        fastAdminEntry: fastAdminEntry,
      ),
    ),
  );
}

class WeightPickerSheet extends StatefulWidget {
  const WeightPickerSheet({
    super.key,
    required this.product,
    this.initialGrams,
    this.initialNotes,
    this.title,
    this.labelFor,
    this.fastAdminEntry = false,
  });

  final Product product;

  /// The weight already in the cart, if any.
  final int? initialGrams;

  /// Optional existing item note to edit.
  final String? initialNotes;

  /// Defaults to [AppLocalizations.chooseWeight].
  final String? title;

  /// Chip label; defaults to [WeightOptions.label].
  final String Function(int grams)? labelFor;

  /// Admin single-step entry: 4 chips + always-visible focused input.
  final bool fastAdminEntry;

  @override
  State<WeightPickerSheet> createState() => _WeightPickerSheetState();
}

enum _WeightUnit { kilo, gram }

class _WeightPickerSheetState extends State<WeightPickerSheet> {
  late int _grams = widget.initialGrams ?? WeightOptions.defaultGrams;
  var _customMode = false;
  var _unit = _WeightUnit.kilo;
  final _customCtrl = TextEditingController();
  final _customFocus = FocusNode();
  final _priceCtrl = TextEditingController();
  final _priceFocus = FocusNode();
  late final _notesCtrl =
      TextEditingController(text: widget.initialNotes ?? '');
  int? _selectedQuickPick;
  double? _selectedPricePick;

  /// Blocks recursive weight ↔ price listener updates.
  var _isUpdatingFields = false;

  List<int> get _presets => widget.fastAdminEntry
      ? WeightOptions.adminQuickPicksInGrams
      : WeightOptions.presetsInGrams;

  String Function(int grams) get _labelFor {
    if (widget.labelFor != null) return widget.labelFor!;
    if (widget.fastAdminEntry) return WeightOptions.adminQuickPickLabel;
    return WeightOptions.label;
  }

  double get _pricePerKg => widget.product.effectivePrice;

  static String _formatKg(int grams) => WeightOptions.kgOf(grams)
      .toStringAsFixed(WeightOptions.maxKgDecimals)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');

  String _weightTextFor(int grams) =>
      _unit == _WeightUnit.kilo ? _formatKg(grams) : '$grams';

  @override
  void initState() {
    super.initState();
    final initial = widget.initialGrams;
    if (widget.fastAdminEntry) {
      // No chip pre-selected unless editing an existing weight that matches.
      if (initial != null && initial > 0) {
        _fillAdmin(initial, selectChip: true);
      } else {
        _syncPriceFromWeight(null);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _customFocus.requestFocus();
        if (_customCtrl.text.isNotEmpty) {
          _customCtrl.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _customCtrl.text.length,
          );
        }
      });
      return;
    }

    if (initial != null && !WeightOptions.presetsInGrams.contains(initial)) {
      _customMode = true;
      _unit = initial % 1000 == 0 ? _WeightUnit.kilo : _WeightUnit.gram;
      _customCtrl.text = _weightTextFor(initial);
      _syncPriceFromWeight(initial);
    } else {
      _syncPriceFromWeight(_grams);
    }
  }

  void _fillAdmin(int grams, {required bool selectChip}) {
    _grams = grams;
    _customMode = true;
    _unit = _WeightUnit.kilo;
    _selectedQuickPick =
        selectChip && WeightOptions.adminQuickPicksInGrams.contains(grams)
            ? grams
            : null;
    _customCtrl.text = _formatKg(grams);
    _syncPriceFromWeight(grams);
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    _customFocus.dispose();
    _priceCtrl.dispose();
    _priceFocus.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  int get _maxGramsLimit => widget.fastAdminEntry
      ? WeightOptions.adminMaxGrams
      : WeightOptions.customerMaxGrams;

  int? get _effectiveGrams {
    if (widget.fastAdminEntry || _customMode) {
      return WeightOptions.parseCustomGrams(
        _customCtrl.text,
        inKilos: _unit == _WeightUnit.kilo,
        maxGramsLimit: _maxGramsLimit,
      );
    }
    return _grams;
  }

  bool get _canSubmit {
    if (_pricePerKg <= 0) return false;
    final g = _effectiveGrams;
    if (g == null || g <= 0) return false;
    final entered = WeightOptions.parsePriceInput(_priceCtrl.text);
    return entered != null && entered > 0;
  }

  /// Weight → price (chips, unit toggle, typing in the weight box).
  void _syncPriceFromWeight(int? grams) {
    if (_isUpdatingFields) return;
    _isUpdatingFields = true;
    try {
      if (grams == null || grams <= 0 || _pricePerKg <= 0) {
        _priceCtrl.text = '';
        _selectedPricePick = null;
        return;
      }
      final price = WeightOptions.priceFor(_pricePerKg, grams);
      _priceCtrl.text = WeightOptions.formatPriceInput(price);
      _selectedPricePick =
          WeightOptions.priceQuickPicks.contains(price) ? price : null;
    } finally {
      _isUpdatingFields = false;
    }
  }

  /// Price → weight (chips or typing in the price box).
  void _syncWeightFromPrice(double? price) {
    if (_isUpdatingFields) return;
    _isUpdatingFields = true;
    try {
      if (price == null || price <= 0 || _pricePerKg <= 0) {
        if (widget.fastAdminEntry || _customMode) {
          _customCtrl.text = '';
        }
        _selectedQuickPick = null;
        return;
      }
      final grams = WeightOptions.gramsForPrice(
        _pricePerKg,
        price,
        maxGramsLimit: _maxGramsLimit,
      );
      if (grams == null) {
        _selectedQuickPick = null;
        return;
      }
      _grams = grams;
      _customMode = true;
      _customCtrl.text = _weightTextFor(grams);
      _selectedQuickPick = _presets.contains(grams) ? grams : null;
      _selectedPricePick =
          WeightOptions.priceQuickPicks.contains(price) ? price : null;
    } finally {
      _isUpdatingFields = false;
    }
  }

  void _selectPreset(int grams) {
    if (widget.fastAdminEntry) {
      // One-tap: pick weight → sync price → return selection immediately.
      _fillAdmin(grams, selectChip: true);
      _submit();
      return;
    }
    setState(() {
      _customMode = false;
      _grams = grams;
      _selectedQuickPick = grams;
      _syncPriceFromWeight(grams);
    });
  }

  void _selectPricePick(double price) {
    _selectedPricePick = price;
    _syncWeightFromPrice(price);
    // Keep the typed amount exactly as the chip (not the re-priced total).
    if (!_isUpdatingFields) {
      _isUpdatingFields = true;
      _priceCtrl.text = WeightOptions.formatPriceInput(price);
      _isUpdatingFields = false;
    }
    if (widget.fastAdminEntry) {
      _submit();
      return;
    }
    setState(() {});
    _customFocus.requestFocus();
  }

  void _openCustom() {
    setState(() {
      _customMode = true;
      if (_customCtrl.text.trim().isEmpty) {
        _unit = _WeightUnit.kilo;
        _customCtrl.text = _formatKg(_grams);
      }
      _syncPriceFromWeight(_effectiveGrams);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _customFocus.requestFocus();
    });
  }

  void _onWeightChanged(String _) {
    if (_isUpdatingFields) return;
    final grams = WeightOptions.parseCustomGrams(
      _customCtrl.text,
      inKilos: _unit == _WeightUnit.kilo,
      maxGramsLimit: _maxGramsLimit,
    );
    setState(() {
      if (grams != null) _grams = grams;
      if (widget.fastAdminEntry) {
        _selectedQuickPick = grams != null &&
                WeightOptions.adminQuickPicksInGrams.contains(grams)
            ? grams
            : null;
      } else {
        _selectedQuickPick =
            grams != null && WeightOptions.presetsInGrams.contains(grams)
                ? grams
                : null;
      }
      _syncPriceFromWeight(grams);
    });
  }

  void _onPriceChanged(String _) {
    if (_isUpdatingFields) return;
    final price = WeightOptions.parsePriceInput(_priceCtrl.text);
    setState(() {
      _selectedPricePick =
          price != null && WeightOptions.priceQuickPicks.contains(price)
              ? price
              : null;
      _syncWeightFromPrice(price);
    });
  }

  void _submit() {
    final grams = _effectiveGrams;
    if (grams == null || grams <= 0) return;
    if (_pricePerKg <= 0) return;
    final entered = WeightOptions.parsePriceInput(_priceCtrl.text);
    if (entered == null || entered <= 0) return;
    final notes = _notesCtrl.text.trim();
    Navigator.of(context).pop(
      WeightSelection(
        grams: grams,
        notes: notes.isEmpty ? null : notes,
      ),
    );
  }

  Widget _weightInput(AppPalette palette) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextField(
            key: const Key('weight-sheet-custom-input'),
            controller: _customCtrl,
            focusNode: _customFocus,
            autofocus: widget.fastAdminEntry,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
            ),
            textInputAction: widget.fastAdminEntry
                ? TextInputAction.done
                : TextInputAction.next,
            inputFormatters: [
              _WeightInputFormatter(inKilos: _unit == _WeightUnit.kilo),
            ],
            onChanged: _onWeightChanged,
            onSubmitted: (_) {
              if (widget.fastAdminEntry) {
                if (_canSubmit) _submit();
              } else {
                _priceFocus.requestFocus();
              }
            },
            decoration: InputDecoration(
              hintText: _unit == _WeightUnit.kilo ? 'مثال: 0.125' : 'مثال: 125',
              isDense: true,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SegmentedButton<_WeightUnit>(
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          segments: const [
            ButtonSegment(
              value: _WeightUnit.kilo,
              label:
                  Text('كيلو', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
            ButtonSegment(
              value: _WeightUnit.gram,
              label:
                  Text('جرام', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
          selected: {_unit},
          onSelectionChanged: (next) {
            final unit = next.first;
            final current = WeightOptions.parseCustomGrams(
              _customCtrl.text,
              inKilos: _unit == _WeightUnit.kilo,
              maxGramsLimit: _maxGramsLimit,
            );
            setState(() {
              _unit = unit;
              if (current != null) {
                _isUpdatingFields = true;
                _customCtrl.text = _weightTextFor(current);
                _customCtrl.selection = TextSelection.collapsed(
                  offset: _customCtrl.text.length,
                );
                _isUpdatingFields = false;
                _syncPriceFromWeight(current);
              }
            });
          },
        ),
      ],
    );
  }

  Widget _priceInput(AppPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('weight-sheet-price'),
          controller: _priceCtrl,
          focusNode: _priceFocus,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textInputAction: TextInputAction.done,
          textDirection: TextDirection.rtl,
          inputFormatters: const [_PriceInputFormatter()],
          onChanged: _onPriceChanged,
          onSubmitted: (_) {
            if (_canSubmit) _submit();
          },
          decoration: const InputDecoration(
            labelText: 'السعر المطلوب (ج.م)',
            hintText: 'مثال: 50.00',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final amount in WeightOptions.priceQuickPicks)
              ChoiceChip(
                key: Key('weight-sheet-price-chip-${amount.toInt()}'),
                label: Text('${amount.toInt()} ج.م'),
                selected: _selectedPricePick == amount,
                showCheckmark: false,
                selectedColor: AppColors.primary,
                backgroundColor: palette.card,
                labelStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: _selectedPricePick == amount
                      ? AppColors.onPrimary
                      : palette.onSurface,
                ),
                side: BorderSide(
                  color: palette.accent.withValues(alpha: 0.15),
                ),
                shape: const StadiumBorder(),
                onSelected: (_) => _selectPricePick(amount),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    final isUpdate = widget.initialGrams != null;
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final labelFor = _labelFor;
    final showInput = widget.fastAdminEntry || _customMode;

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.title ?? l10n.chooseWeight,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 4),
            Text(
              product.name.isEmpty ? l10n.product : product.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            Text(
              l10n.pricePerKilo(AppCurrency.of(product.effectivePrice)),
              style: TextStyle(fontSize: 13, color: palette.muted),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final grams in _presets)
                  ChoiceChip(
                    label: Text(labelFor(grams)),
                    selected: widget.fastAdminEntry
                        ? _selectedQuickPick == grams
                        : (!_customMode && _grams == grams),
                    showCheckmark: false,
                    selectedColor: AppColors.primary,
                    backgroundColor: palette.card,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: (widget.fastAdminEntry
                              ? _selectedQuickPick == grams
                              : (!_customMode && _grams == grams))
                          ? AppColors.onPrimary
                          : palette.onSurface,
                    ),
                    side: BorderSide(
                      color: palette.accent.withValues(alpha: 0.15),
                    ),
                    shape: const StadiumBorder(),
                    onSelected: (_) => _selectPreset(grams),
                  ),
                if (!widget.fastAdminEntry)
                  ChoiceChip(
                    key: const Key('weight-sheet-custom-chip'),
                    avatar: Icon(
                      Icons.edit_outlined,
                      size: 16,
                      color:
                          _customMode ? AppColors.onPrimary : palette.onSurface,
                    ),
                    label: const Text('تخصيص وزن'),
                    selected: _customMode,
                    showCheckmark: false,
                    selectedColor: AppColors.primary,
                    backgroundColor: palette.card,
                    labelStyle: TextStyle(
                      fontWeight: FontWeight.w800,
                      color:
                          _customMode ? AppColors.onPrimary : palette.onSurface,
                    ),
                    side: BorderSide(
                      color: palette.accent.withValues(alpha: 0.15),
                    ),
                    shape: const StadiumBorder(),
                    onSelected: (_) => _openCustom(),
                  ),
              ],
            ),
            if (showInput) ...[
              const SizedBox(height: 14),
              _weightInput(palette),
            ],
            const SizedBox(height: 16),
            TextField(
              key: const Key('weight-sheet-item-notes'),
              controller: _notesCtrl,
              maxLines: 2,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'ملاحظة للصنف',
                hintText: 'مثال: على ربعين، تقطيع رفيع...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 16),
            _priceInput(palette),
            const SizedBox(height: 16),
            SizedBox(
              height: 54,
              child: FilledButton(
                key: const Key('weight-sheet-submit'),
                onPressed: _canSubmit ? _submit : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.secondary,
                  foregroundColor: AppColors.onSecondary,
                  disabledBackgroundColor:
                      AppColors.secondary.withValues(alpha: 0.35),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                child: Text(isUpdate ? l10n.updateWeight : l10n.addToCart),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Digits + one decimal point; normalizes Arabic separators/digits as typed.
class _WeightInputFormatter extends TextInputFormatter {
  _WeightInputFormatter({required this.inKilos});

  final bool inKilos;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final normalized = WeightOptions.normalizeDecimalInput(newValue.text);
    if (normalized.isEmpty) {
      return newValue.copyWith(
          text: '', selection: const TextSelection.collapsed(offset: 0));
    }

    // Allow intermediate "1." while typing.
    if (normalized == '.') {
      return const TextEditingValue(
        text: '0.',
        selection: TextSelection.collapsed(offset: 2),
      );
    }

    final parts = normalized.split('.');
    if (parts.length > 2) return oldValue;
    if (!RegExp(r'^\d*\.?\d*$').hasMatch(normalized)) return oldValue;

    if (parts.length == 2) {
      final maxDec = inKilos ? WeightOptions.maxKgDecimals : 0;
      if (parts[1].length > maxDec) {
        // Grams mode: no fraction; kilos: cap at 3 decimals.
        if (maxDec == 0) {
          return TextEditingValue(
            text: parts[0],
            selection: TextSelection.collapsed(offset: parts[0].length),
          );
        }
        final clipped = '${parts[0]}.${parts[1].substring(0, maxDec)}';
        return TextEditingValue(
          text: clipped,
          selection: TextSelection.collapsed(offset: clipped.length),
        );
      }
    }

    if (normalized == newValue.text) return newValue;
    return TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }
}

/// Digits + up to 2 decimal places for an EGP amount.
class _PriceInputFormatter extends TextInputFormatter {
  const _PriceInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final normalized = WeightOptions.normalizeDecimalInput(newValue.text);
    if (normalized.isEmpty) {
      return newValue.copyWith(
        text: '',
        selection: const TextSelection.collapsed(offset: 0),
      );
    }
    if (normalized == '.') {
      return const TextEditingValue(
        text: '0.',
        selection: TextSelection.collapsed(offset: 2),
      );
    }
    final parts = normalized.split('.');
    if (parts.length > 2) return oldValue;
    if (!RegExp(r'^\d*\.?\d*$').hasMatch(normalized)) return oldValue;
    if (parts.length == 2 && parts[1].length > 2) {
      final clipped = '${parts[0]}.${parts[1].substring(0, 2)}';
      return TextEditingValue(
        text: clipped,
        selection: TextSelection.collapsed(offset: clipped.length),
      );
    }
    if (normalized == newValue.text) return newValue;
    return TextEditingValue(
      text: normalized,
      selection: TextSelection.collapsed(offset: normalized.length),
    );
  }
}
