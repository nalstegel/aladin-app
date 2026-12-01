import '../models/enums.dart';

/// Samodejna povezava poštne številke in kraja za Naš prevzem (v3 spec §1).
///
/// Namenoma pokriva samo Ljubljano — večina naročil je od tam, za vse ostalo
/// delavec obe polji vpiše ročno.
const String _ljubljanaPostalCode = '1000';
const String _ljubljanaCity = 'Ljubljana';

/// Kraj, ki ga predlagamo za vpisano poštno številko, ali null, če je ne
/// poznamo.
String? cityForPostalCode(String postalCode) {
  return postalCode.trim() == _ljubljanaPostalCode ? _ljubljanaCity : null;
}

/// Poštna številka, ki jo predlagamo za vpisani kraj, ali null, če ga ne
/// poznamo.
String? postalCodeForCity(String city) {
  return city.trim().toLowerCase() == _ljubljanaCity.toLowerCase()
      ? _ljubljanaPostalCode
      : null;
}

/// Privzeta pošta in kraj za območje; Dolenjska ju nima.
({String postal, String city}) defaultAddressFor(OrderLocation location) =>
    switch (location) {
      OrderLocation.ljubljana => (postal: '1000', city: 'Ljubljana'),
      OrderLocation.maribor => (postal: '2000', city: 'Maribor'),
      OrderLocation.celje => (postal: '3000', city: 'Celje'),
      OrderLocation.dolenjska => (postal: '', city: ''),
    };

/// Ali naslov še ni ročno vpisan (prazen ali privzet za katero od območij).
bool isDefaultAddress(String postal, String city) =>
    (postal.trim().isEmpty && city.trim().isEmpty) ||
    OrderLocation.values
        .map(defaultAddressFor)
        .contains((postal: postal.trim(), city: city.trim()));
