import 'enums.dart';

/// Naslov, razdeljen kot v obrazcih.
class CustomerAddress {
  const CustomerAddress({
    this.street = '',
    this.postalCode = '',
    this.city = '',
  });

  final String street;
  final String postalCode;
  final String city;

  bool get isEmpty => full.isEmpty;

  /// "Trubarjeva 12, 1000 Ljubljana"
  String get full => [
        street.trim(),
        [postalCode.trim(), city.trim()].where((e) => e.isNotEmpty).join(' '),
      ].where((e) => e.isNotEmpty).join(', ');

  /// Obratno od [full]; kar ni v tej obliki, ostane v celoti v ulici.
  factory CustomerAddress.parse(String text) {
    final t = text.trim();
    final m = RegExp(r'^(.*?)(?:,\s*)?(\d{4})\s+([^,]+)$').firstMatch(t);
    if (m == null) return CustomerAddress(street: t);
    return CustomerAddress(
      street: m.group(1)!.trim(),
      postalCode: m.group(2)!,
      city: m.group(3)!.trim(),
    );
  }

  Map<String, dynamic> toJson() =>
      {'street': street, 'postalCode': postalCode, 'city': city};

  factory CustomerAddress.fromJson(Map<String, dynamic> j) => CustomerAddress(
        street: j['street'] as String? ?? '',
        postalCode: j['postalCode'] as String? ?? '',
        city: j['city'] as String? ?? '',
      );
}

class Customer {
  final String id;
  final CustomerType type;
  final String name;
  final String phone;
  final String email;
  final String address;
  final String city;
  final String postalCode;

  /// Drugi naslovi, s katerih smo že prevzeli (poleg naslova v profilu).
  final List<CustomerAddress> otherAddresses;

  /// Samo za podjetja.
  final String taxId;
  final String contactPerson;

  /// Samodejno predlagan popust pri končni obdelavi (%).
  final double defaultDiscountPercent;
  final String notes;
  final DateTime createdAt;

  const Customer({
    required this.id,
    required this.type,
    required this.name,
    this.phone = '',
    this.email = '',
    this.address = '',
    this.city = '',
    this.postalCode = '',
    this.otherAddresses = const [],
    this.taxId = '',
    this.contactPerson = '',
    this.defaultDiscountPercent = 0,
    this.notes = '',
    required this.createdAt,
  });

  bool get isCompany => type == CustomerType.company;

  CustomerAddress get mainAddress =>
      CustomerAddress(street: address, postalCode: postalCode, city: city);

  String get fullAddress {
    final parts = [
      address,
      [postalCode, city].where((e) => e.isNotEmpty).join(' '),
    ].where((e) => e.isNotEmpty).toList();
    return parts.join(', ');
  }

  String get initials {
    final words =
        name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    String head(String w, int n) =>
        (w.length <= n ? w : w.substring(0, n)).toUpperCase();
    if (words.length == 1) return head(words.first, 2);
    return '${head(words[0], 1)}${head(words[1], 1)}';
  }

  Customer copyWith({
    CustomerType? type,
    String? name,
    String? phone,
    String? email,
    String? address,
    String? city,
    String? postalCode,
    List<CustomerAddress>? otherAddresses,
    String? taxId,
    String? contactPerson,
    double? defaultDiscountPercent,
    String? notes,
  }) {
    return Customer(
      id: id,
      type: type ?? this.type,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      address: address ?? this.address,
      city: city ?? this.city,
      postalCode: postalCode ?? this.postalCode,
      otherAddresses: otherAddresses ?? this.otherAddresses,
      taxId: taxId ?? this.taxId,
      contactPerson: contactPerson ?? this.contactPerson,
      defaultDiscountPercent:
          defaultDiscountPercent ?? this.defaultDiscountPercent,
      notes: notes ?? this.notes,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'name': name,
        'phone': phone,
        'email': email,
        'address': address,
        'city': city,
        'postalCode': postalCode,
        'otherAddresses': [for (final a in otherAddresses) a.toJson()],
        'taxId': taxId,
        'contactPerson': contactPerson,
        'defaultDiscountPercent': defaultDiscountPercent,
        'notes': notes,
        'createdAt': createdAt.toIso8601String(),
      };

  factory Customer.fromJson(Map<String, dynamic> j) => Customer(
        id: j['id'] as String,
        type: CustomerType.values.byName(j['type'] as String),
        name: j['name'] as String,
        phone: j['phone'] as String? ?? '',
        email: j['email'] as String? ?? '',
        address: j['address'] as String? ?? '',
        city: j['city'] as String? ?? '',
        postalCode: j['postalCode'] as String? ?? '',
        otherAddresses: [
          for (final a in j['otherAddresses'] as List? ?? const [])
            CustomerAddress.fromJson((a as Map).cast<String, dynamic>()),
        ],
        taxId: j['taxId'] as String? ?? '',
        contactPerson: j['contactPerson'] as String? ?? '',
        defaultDiscountPercent:
            (j['defaultDiscountPercent'] as num?)?.toDouble() ?? 0,
        notes: j['notes'] as String? ?? '',
        createdAt: DateTime.parse(j['createdAt'] as String),
      );
}
