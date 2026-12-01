import 'dart:io';

import 'package:aladin/core/address.dart';
import 'package:aladin/core/order_id.dart';
import 'package:aladin/data/local_files.dart';
import 'package:aladin/models/enums.dart';
import 'package:aladin/ui/widgets/common.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('zapis preživi nov zagon, poškodovana datoteka ne podre ostalih', () {
    final dir = Directory.systemTemp.createTempSync('aladin');
    addTearDown(() => dir.deleteSync(recursive: true));
    DiskFiles(dir)
      ..write('outbox', 'a', {'ime': 'Renčelj'})
      ..write('outbox', 'b', {'x': 1})
      ..delete('outbox', 'b');
    File('${dir.path}/outbox/pokvarjen.json').writeAsStringSync('{');

    final read = DiskFiles(dir).readAll('outbox');
    expect(read, {
      'a': {'ime': 'Renčelj'},
    });
    expect(File('${dir.path}/outbox/pokvarjen.json').existsSync(), isTrue);
  });

  test('zaporedno mesto iz ID-ja je obratno od buildOrderId', () {
    for (final n in [1, 999, 1000, 2500]) {
      for (final l in OrderLocation.values) {
        expect(orderSeqOf(l, buildOrderId(l, n)), n);
      }
    }
    expect(orderSeqOf(OrderLocation.ljubljana, 'MB-001'), isNull);
    expect(orderSeqOf(OrderLocation.ljubljana, 'LJ-001-2'), isNull);
    expect(orderSeqOf(OrderLocation.ljubljana, '1849'), isNull);
  });

  test('privzeta pošta in kraj po območju', () {
    expect(defaultAddressFor(OrderLocation.maribor),
        (postal: '2000', city: 'Maribor'));
    expect(defaultAddressFor(OrderLocation.celje),
        (postal: '3000', city: 'Celje'));
    expect(defaultAddressFor(OrderLocation.ljubljana),
        (postal: '1000', city: 'Ljubljana'));
    expect(isDefaultAddress('2000', 'Maribor'), isTrue);
    expect(isDefaultAddress('', ''), isTrue);
    expect(isDefaultAddress('1234', 'Mengeš'), isFalse);
  });

  testWidgets('X v iskanju počisti besedilo in obnovi seznam', (tester) async {
    final c = TextEditingController();
    addTearDown(c.dispose);
    final seen = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SearchField(hint: 'Išči', controller: c, onChanged: seen.add),
      ),
    ));
    expect(find.byIcon(Icons.close), findsNothing);

    await tester.enterText(find.byType(TextField), 'darja');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();

    expect(c.text, '');
    expect(seen, ['darja', '']);
    expect(find.byIcon(Icons.close), findsNothing);
  });
}
