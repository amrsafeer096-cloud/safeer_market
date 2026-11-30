import '../../auth/domain/customer_phone.dart';
import '../../auth/domain/egyptian_phone.dart';

/// Checkout delivery phone: Egypt mobiles stay local `01…`; other countries
/// store E.164 (`+9665…`) so OTP / Fujitsu sync can plug in cleanly.
abstract final class DeliveryPhone {
  /// Egypt → [EgyptianPhone.isValid] (010/011/012/015). Other countries →
  /// 7–15 digit international national part via [CustomerPhone.isValid].
  static bool isValid({
    required PhoneCountry country,
    required String nationalRaw,
  }) {
    if (country.dialCode == '20') {
      return EgyptianPhone.isValid(nationalRaw);
    }
    return CustomerPhone.isValid(country: country, nationalRaw: nationalRaw);
  }

  static bool isValidStored(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    final parsed = CustomerPhone.parse(raw);
    return isValid(country: parsed.country, nationalRaw: parsed.national);
  }

  static String toStorage(PhoneCountry country, String nationalRaw) =>
      CustomerPhone.toStorage(country, nationalRaw);
}
