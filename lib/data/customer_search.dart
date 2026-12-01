import '../models/customer.dart';
import '../models/order.dart';
import 'order_phases.dart';

/// Telefonska številka za primerjavo: "+386 31 123 456", "00386 31…" in
/// "031 123 456" so ista številka.
String phoneDigits(String raw) {
  var d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('00386')) {
    d = '0${d.substring(5)}';
  } else if (d.startsWith('386') && raw.trim().startsWith('+')) {
    d = '0${d.substring(3)}';
  }
  return d;
}

/// Stranke, ki ustrezajo vnosu: po telefonu (od 3 števk) ali imenu (od 2
/// znakov; vrstni red besed in šumniki niso pomembni). Kdor ustreza obojemu,
/// je prvi, nato ujemanja od začetka imena ali številke.
List<Customer> matchCustomers(
  List<Customer> all, {
  String phone = '',
  String name = '',
  int limit = 5,
}) {
  final digits = phoneDigits(phone);
  final words = foldForSearch(name.trim())
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  final byPhone = digits.length >= 3;
  final byName = words.isNotEmpty && words.join().length >= 2;
  if (!byPhone && !byName) return const [];

  int score(Customer c) {
    var s = 0;
    if (byPhone) {
      final p = phoneDigits(c.phone);
      if (p == digits) {
        s += 8;
      } else if (p.startsWith(digits)) {
        s += 5;
      } else if (p.contains(digits)) {
        s += 4;
      }
    }
    if (byName) {
      final parts = foldForSearch(c.name).split(RegExp(r'\s+'));
      if (words.every((w) => parts.any((p) => p.startsWith(w)))) {
        s += 3;
      } else if (words.every((w) => parts.any((p) => p.contains(w)))) {
        s += 2;
      }
    }
    return s;
  }

  final hits = [
    for (final c in all)
      if (score(c) case final s when s > 0) (c, s),
  ]..sort((a, b) {
      if (a.$2 != b.$2) return b.$2.compareTo(a.$2);
      return foldForSearch(a.$1.name).compareTo(foldForSearch(b.$1.name));
    });
  return [for (final h in hits.take(limit)) h.$1];
}

/// Stranka s to številko že obstaja (cela številka, ne del nje).
Customer? customerWithPhone(List<Customer> all, String phone) {
  final digits = phoneDigits(phone);
  if (digits.length < 6) return null;
  for (final c in all) {
    if (phoneDigits(c.phone) == digits) return c;
  }
  return null;
}

/// Naslovi stranke: najprej iz profila, nato shranjeni dodatni in tisti s
/// prejšnjih naročil. Brez ponovitev.
List<CustomerAddress> addressesOf(Customer c, Iterable<WorkOrder> orders) {
  final out = <CustomerAddress>[];
  void add(CustomerAddress a) {
    if (a.isEmpty) return;
    final key = foldForSearch(a.full);
    if (out.any((x) => foldForSearch(x.full) == key)) return;
    out.add(a);
  }

  add(c.mainAddress);
  c.otherAddresses.forEach(add);
  for (final o in orders) {
    if (o.customerId == c.id) add(CustomerAddress.parse(o.customerAddress));
  }
  return out;
}
