import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/address.dart';
import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/customer_search.dart';
import '../../data/order_drafts.dart';
import '../../data/providers.dart';
import '../../models/customer.dart';
import '../../models/enums.dart';
import '../../models/order.dart';
import '../orders/new_order_screen.dart';
import '../orders/number_reservation.dart';
import '../orders/pickup_sheet.dart';
import '../widgets/common.dart';
import '../widgets/extra_choice.dart';
import '../widgets/form_memory.dart';
import '../widgets/delivery_fee_stepper.dart';
import '../widgets/pickup_window_picker.dart';

/// Hiter vnos naročila na vrhu Danes (v3 spec §1, V8 §1): telefon → ime →
/// Pripeljano/Naš prevzem → regija → število kosov → Ustvari naročilo. To je
/// edino glavno mesto za ustvarjanje naročil; na strani Naročila ni + gumba.
///
/// Za vse ostalo (B2B, opombe, poljubni datumi) ostaja polni obrazec za Novo
/// naročilo, dosegljiv iz povezave na dnu tega kartona.
class QuickOrderCard extends ConsumerStatefulWidget {
  const QuickOrderCard({super.key});

  @override
  ConsumerState<QuickOrderCard> createState() => _QuickOrderCardState();
}

class _QuickOrderCardState extends ConsumerState<QuickOrderCard>
    with FormMemory {
  final _phone = TextEditingController();
  final _name = TextEditingController();
  final _street = TextEditingController();
  final _postal = TextEditingController(text: '1000');
  final _city = TextEditingController(text: 'Ljubljana');

  Customer? _customer;
  // Uporabnik je izrecno potrdil "nova stranka" — skrije seznam ujemanj, dokler
  // ne spremeni telefona ali imena.
  bool _forceNewCustomer = false;
  OrderChannel _channel = OrderChannel.dropoff;
  OrderLocation _location = OrderLocation.ljubljana;
  int _itemCount = 1;
  double _deliveryFee = 0;
  DateTime _pickupDate = DateTime.now();

  /// Dan je izbral človek; sicer naročilo nima termina (današnji datum je samo
  /// predlog).
  bool _dateChosen = false;
  TimeOfDay? _pickupStart;
  TimeOfDay? _pickupEnd;

  @override
  void initState() {
    super.initState();
    _postal.addListener(_onPostalChanged);
    _city.addListener(_onCityChanged);
    restoreForm();
    // Ta polja nimajo svojega setState.
    for (final c in [_street, _postal, _city]) {
      c.addListener(_onAddressEdited);
    }
  }

  @override
  String get formKey => 'hiter-vnos';

  @override
  bool get keepFormOnClose => true;

  @override
  Map<String, dynamic>? formToJson() {
    if (_customer == null &&
        [_phone, _name, _street].every((c) => c.text.trim().isEmpty)) {
      return null;
    }
    return {
      'phone': _phone.text,
      'name': _name.text,
      'street': _street.text,
      'postal': _postal.text,
      'city': _city.text,
      'customer': _customer?.toJson(),
      'forceNew': _forceNewCustomer,
      'channel': _channel.name,
      'location': _location.name,
      'itemCount': _itemCount,
      'deliveryFee': _deliveryFee,
      'pickupDate': _pickupDate.toIso8601String(),
      'dateChosen': _dateChosen,
      'start': _minutes(_pickupStart),
      'end': _minutes(_pickupEnd),
    };
  }

  static int? _minutes(TimeOfDay? t) =>
      t == null ? null : t.hour * 60 + t.minute;

  static TimeOfDay? _time(Object? minutes) => minutes == null
      ? null
      : TimeOfDay(hour: (minutes as int) ~/ 60, minute: minutes % 60);

  @override
  void formFromJson(Map<String, dynamic> j) {
    _linkingAddress = true;
    _phone.text = j['phone'] as String;
    _name.text = j['name'] as String;
    _street.text = j['street'] as String;
    _postal.text = j['postal'] as String;
    _city.text = j['city'] as String;
    _linkingAddress = false;
    _customer = j['customer'] == null
        ? null
        : Customer.fromJson(j['customer'] as Map<String, dynamic>);
    _forceNewCustomer = j['forceNew'] as bool;
    _channel = OrderChannel.values.byName(j['channel'] as String);
    _location = OrderLocation.values.byName(j['location'] as String);
    _itemCount = j['itemCount'] as int;
    _deliveryFee = (j['deliveryFee'] as num).toDouble();
    final date = DateTime.parse(j['pickupDate'] as String);
    final now = DateTime.now();
    final past = date.isBefore(DateTime(now.year, now.month, now.day));
    _pickupDate = past ? now : date;
    _dateChosen = !past && (j['dateChosen'] as bool? ?? false);
    _pickupStart = _time(j['start']);
    _pickupEnd = _time(j['end']);
  }

  /// Ročno popravljen naslov ni več eden od ponujenih.
  void _onAddressEdited() {
    if (_linkingAddress) {
      rememberForm();
    } else if (mounted) {
      setState(() {});
    }
  }

  bool _linkingAddress = false;
  void _onPostalChanged() {
    if (_linkingAddress) return;
    final city = cityForPostalCode(_postal.text);
    if (city == null || _city.text.trim().isNotEmpty) return;
    _linkingAddress = true;
    _city.text = city;
    _linkingAddress = false;
  }

  void _onCityChanged() {
    if (_linkingAddress) return;
    final postal = postalCodeForCity(_city.text);
    if (postal == null || _postal.text.trim().isNotEmpty) return;
    _linkingAddress = true;
    _postal.text = postal;
    _linkingAddress = false;
  }

  @override
  void dispose() {
    _phone.dispose();
    _name.dispose();
    _street.dispose();
    _postal.dispose();
    _city.dispose();
    super.dispose();
  }

  List<Customer> get _customers => ref.read(repositoryProvider).customers;

  /// Obstoječa stranka z natanko to številko: nove z isto ne ustvarimo, dokler
  /// tega kdo izrecno ne potrdi.
  Customer? get _samePhone =>
      _forceNewCustomer ? null : customerWithPhone(_customers, _phone.text);

  bool get _canSubmit {
    if (_customer != null) return true;
    return _phone.text.trim().isNotEmpty &&
        _name.text.trim().isNotEmpty &&
        _samePhone == null;
  }

  CustomerAddress get _address => CustomerAddress(
        street: _street.text.trim(),
        postalCode: _postal.text.trim(),
        city: _city.text.trim(),
      );

  void _setAddress(CustomerAddress a) {
    // Vsa tri polja skupaj: samodejno dopolnjevanje kraja tu ne velja.
    _linkingAddress = true;
    _street.text = a.street;
    _postal.text = a.postalCode;
    _city.text = a.city;
    _linkingAddress = false;
  }

  void _clearAddress() {
    final d = defaultAddressFor(_location);
    _setAddress(CustomerAddress(postalCode: d.postal, city: d.city));
  }

  List<CustomerAddress> _addressesOf(Customer c) =>
      addressesOf(c, ref.read(repositoryProvider).orders);

  void _selectCustomer(Customer c) => setState(() {
        _customer = c;
        // Kar je bilo vtipkano za iskanje, ni podatek nove stranke.
        _phone.clear();
        _name.clear();
        _forceNewCustomer = false;
        final known = _addressesOf(c);
        if (known.isEmpty) {
          _clearAddress();
        } else {
          _setAddress(known.first);
        }
      });

  void _unselectCustomer() => setState(() {
        _customer = null;
        _clearAddress();
      });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          if (formRestored)
            const Padding(
              padding: EdgeInsets.fromLTRB(14, 12, 14, 0),
              child: RestoredNote(),
            ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(Icons.bolt, color: AppColors.primary, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Hiter vnos naročila',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
          // Obrazec je vedno odprt — to je glavno mesto za sprejem naročila.
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: _form(),
          ),
        ],
      ),
    );
  }

  Widget _form() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 1),
        const SizedBox(height: 12),
        _customerSection(),
        const SizedBox(height: 12),
        const Text('Način', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        SegmentedButton<OrderChannel>(
          segments: const [
            ButtonSegment(
              value: OrderChannel.dropoff,
              icon: Icon(Icons.storefront_outlined, size: 16),
              label: Text('Pripeljano'),
            ),
            ButtonSegment(
              value: OrderChannel.delivery,
              icon: Icon(Icons.local_shipping_outlined, size: 16),
              label: Text('Naš prevzem'),
            ),
          ],
          selected: {_channel},
          onSelectionChanged: (s) => setState(() => _channel = s.first),
        ),
        const SizedBox(height: 12),
        const Text('Regija', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        SegmentedButton<OrderLocation>(
          segments: [
            for (final l in OrderLocation.values)
              ButtonSegment(
                value: l,
                label: Text(l.code, maxLines: 1, softWrap: false),
              ),
          ],
          // Brez kljukice — sicer oznaka nima prostora in se prelomi.
          showSelectedIcon: false,
          selected: {_location},
          onSelectionChanged: (s) => _onLocation(s.first),
        ),
        // Pripeljano naslova ne potrebuje.
        if (_channel == OrderChannel.delivery) ...[
          const SizedBox(height: 12),
          const Text('Naslov prevzema', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          ..._addressChoices(),
          TextField(
            controller: _street,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Ulica in hišna št.'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              SizedBox(
                width: 110,
                child: TextField(
                  controller: _postal,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Pošta'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _city,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(labelText: 'Kraj'),
                ),
              ),
            ],
          ),
        ],
        if (_channel == OrderChannel.delivery) ...[
          const SizedBox(height: 12),
          const Text('Termin prevzema', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          PickupWindowPicker(
            date: _pickupDate,
            onDateChanged: (d) => setState(() {
              _pickupDate = d;
              _dateChosen = true;
            }),
            start: _pickupStart,
            end: _pickupEnd,
            onWindowChanged: (start, end) => setState(() {
              _pickupStart = start;
              _pickupEnd = end;
              _dateChosen = true;
            }),
          ),
          if (!_dateChosen)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Termin ni izbran: naročilo bo brez datuma prevzema.',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
            ),
          const SizedBox(height: 12),
          DeliveryFeeStepper(
            value: _deliveryFee,
            onChanged: (v) => setState(() => _deliveryFee = v),
          ),
        ],
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Število kosov', style: TextStyle(fontSize: 14)),
            Row(
              children: [
                IconButton.filledTonal(
                  onPressed:
                      _itemCount > 1 ? () => setState(() => _itemCount--) : null,
                  icon: const Icon(Icons.remove),
                ),
                SizedBox(
                  width: 40,
                  child: Text(
                    '$_itemCount',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                  ),
                ),
                IconButton.filledTonal(
                  onPressed:
                      _itemCount < 50 ? () => setState(() => _itemCount++) : null,
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _canSubmit && !_submitting ? _submit : null,
            icon: const Icon(Icons.check),
            label: Text('Ustvari naročilo · ${Fmt.pieces(_itemCount)}'),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NewOrderScreen()),
            ),
            child: const Text('Polni obrazec (B2B, opombe, drugi termini)'),
          ),
        ),
      ],
    );
  }

  Widget _customerSection() {
    final c = _customer;
    if (c != null) return _selectedCustomer(c);

    ref.watch(repositoryProvider.select((s) => s.customers));
    final matches = _forceNewCustomer
        ? const <Customer>[]
        : matchCustomers(_customers, phone: _phone.text, name: _name.text);
    final same = _samePhone;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          onChanged: (_) => setState(() => _forceNewCustomer = false),
          decoration: const InputDecoration(
            labelText: 'Telefon',
            prefixIcon: Icon(Icons.phone_outlined),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          onChanged: (_) => setState(() => _forceNewCustomer = false),
          decoration: const InputDecoration(
            labelText: 'Ime stranke',
            prefixIcon: Icon(Icons.person_outline),
          ),
        ),
        if (matches.isNotEmpty) ...[
          const SizedBox(height: 10),
          const Text(
            'Obstoječe stranke',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          for (final m in matches) ...[
            _matchTile(m),
            const SizedBox(height: 6),
          ],
          TextButton.icon(
            onPressed: () => setState(() => _forceNewCustomer = true),
            icon: const Icon(Icons.person_add_alt, size: 16),
            label: const Text('To je nova stranka'),
          ),
          if (same != null)
            const Text(
              'Stranka s to številko že obstaja. Izberite jo ali potrdite, da '
              'gre za novo.',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
        ],
      ],
    );
  }

  Widget _matchTile(Customer c) {
    final details = [c.phone, c.fullAddress].where((e) => e.isNotEmpty);
    return AppCard(
      key: ValueKey('stranka-${c.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      onTap: () => _selectCustomer(c),
      child: Row(
        children: [
          const Icon(Icons.person_outline,
              size: 16, color: AppColors.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  c.name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (details.isNotEmpty)
                  Text(
                    details.join(' · '),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textMuted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectedCustomer(Customer c) => AppCard(
        accent: AppColors.ready,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            const Icon(Icons.check_circle, color: AppColors.ready, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Izbrana stranka: ${c.name}',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (c.phone.isNotEmpty)
                    Text(
                      c.phone,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            TextButton(
              onPressed: _unselectCustomer,
              child: const Text('Zamenjaj'),
            ),
          ],
        ),
      );

  /// Izbira med naslovi stranke, kadar jih je več. Izbran naslov napolni polja
  /// spodaj, kjer ga je mogoče še spremeniti.
  List<Widget> _addressChoices() {
    final c = _customer;
    if (c == null) return const [];
    final known = _addressesOf(c);
    if (known.isEmpty) {
      return const [
        Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Text(
            'Stranka še nima shranjenega naslova.',
            style: TextStyle(fontSize: 12, color: AppColors.textMuted),
          ),
        ),
      ];
    }
    if (known.length < 2) return const [];
    return [
      for (final a in known) ...[
        SizedBox(
          width: double.infinity,
          child: ChoiceTile(
            label: a.full,
            selected: a.full == _address.full,
            onTap: () => setState(() => _setAddress(a)),
          ),
        ),
        const SizedBox(height: 6),
      ],
      TextButton.icon(
        onPressed: () => setState(_clearAddress),
        icon: const Icon(Icons.add_location_alt_outlined, size: 16),
        label: const Text('Drug naslov'),
      ),
    ];
  }

  /// Pošta in kraj sledita območju, dokler ju kdo ne vpiše ročno.
  void _onLocation(OrderLocation location) {
    // Naslova izbrane stranke menjava regije ne spremeni.
    final follow = isDefaultAddress(_postal.text, _city.text) &&
        (_customer == null || _street.text.trim().isEmpty);
    setState(() => _location = location);
    if (!follow) return;
    final d = defaultAddressFor(location);
    _postal.text = d.postal;
    _city.text = d.city;
  }

  /// Med čakanjem na strežnik (številka naročila) drugi dotik ne sme ustvariti
  /// še enega naročila.
  bool _submitting = false;

  Future<void> _submit() async {
    if (_submitting) return;
    final repo = ref.read(repositoryProvider.notifier);

    // Vse, kar določa naročilo, velja, kot je bilo ob dotiku: med čakanjem na
    // številko se izbira ne sme spremeniti.
    final channel = _channel;
    final location = _location;
    final itemCount = _itemCount;
    final delivery = channel == OrderChannel.delivery;
    final address = _address;

    setState(() => _submitting = true);
    final seq = await tryReserveOrderSeq(ref, location);
    if (!mounted) return;
    setState(() => _submitting = false);

    final handover =
        delivery ? HandoverMode.weDeliver : HandoverMode.customerCollects;

    final picked = _customer;
    final customer = picked == null
        ? repo.createCustomer(
            type: CustomerType.private,
            name: _name.text,
            phone: _phone.text,
            address: delivery ? address.street : '',
            city: delivery ? address.city : '',
            postalCode: delivery ? address.postalCode : '',
          )
        // Najnovejši podatki stranke, ne kopija ob izbiri.
        : ref.read(repositoryProvider).customer(picked.id) ?? picked;

    // Zapomni si ustvarjeno stranko: ponovni poskus je ne sme podvojiti.
    setState(() => _customer = customer);

    // Ulica je obvezni del naslova: sama privzeta pošta in kraj nista naslov.
    final orderAddress =
        delivery && address.street.isNotEmpty ? address.full : null;
    if (orderAddress != null) repo.rememberAddress(customer.id, address);

    DateTime? pickupAt;
    DateTime? pickupWindowEnd;
    if (delivery && _pickupStart != null) {
      DateTime at(TimeOfDay t) => DateTime(_pickupDate.year, _pickupDate.month,
          _pickupDate.day, t.hour, t.minute);
      pickupAt = at(_pickupStart!);
      pickupWindowEnd = _pickupEnd == null ? null : at(_pickupEnd!);
    } else if (delivery && _dateChosen) {
      // Samo dan: prej se je brez ure izgubil tudi dan.
      final day = allDaySlot(_pickupDate);
      pickupAt = day.start;
      pickupWindowEnd = day.end;
    }

    final dueAt = DateTime.now().add(const Duration(days: 7));
    final deliveryFee = delivery ? _deliveryFee : 0.0;

    WorkOrder? order;
    if (seq == null) {
      // Brez povezave: stranka je že v vrsti za pošiljanje, naročilo počaka
      // na številko.
      final saved = saveOrderDraft(
        context,
        ref,
        OrderDraft(
          id: OrderDraftsNotifier.newId(),
          at: DateTime.now(),
          customer: customer,
          location: location,
          channel: channel,
          handover: handover,
          itemCount: itemCount,
          pickupAt: pickupAt,
          pickupWindowEnd: pickupWindowEnd,
          dueAt: dueAt,
          deliveryFee: deliveryFee,
          address: orderAddress,
        ),
      );
      if (!saved) return;
    } else {
      order = repo.createOrder(
        customer: customer,
        location: location,
        channel: channel,
        handover: handover,
        itemCount: itemCount,
        pickupAt: pickupAt,
        pickupWindowEnd: pickupWindowEnd,
        dueAt: dueAt,
        deliveryFee: deliveryFee,
        address: orderAddress,
        reservedSeq: seq,
      );
    }

    setState(() {
      formRestored = false;
      _phone.clear();
      _name.clear();
      _clearAddress();
      _customer = null;
      _forceNewCustomer = false;
      _channel = OrderChannel.dropoff;
      _itemCount = 1;
      _deliveryFee = 0;
      _pickupDate = DateTime.now();
      _dateChosen = false;
      _pickupStart = null;
      _pickupEnd = null;
    });

    // Pripeljano: najprej hiter korak prevzema, nato etikete (V8 §2).
    if (order != null) continueAfterOrderCreated(context, order);
  }
}
