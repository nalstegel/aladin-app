import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/catalog.dart';
import '../../models/customer.dart';
import '../../models/enums.dart';
import '../../models/order.dart';
import '../customers/customer_form.dart';
import '../widgets/common.dart';
import '../widgets/delivery_fee_stepper.dart';
import '../widgets/extra_choice.dart';
import '../widgets/pickup_window_picker.dart';
import 'return_term_sheet.dart';

/// Urejanje podatkov obstoječega naročila (stranka, kanal, termini,
/// doplačila prevzema, opomba). Območje se ne spreminja — določilo je
/// predpono ID-ja ob ustvarjanju in bi sprememba naredila neskladje z že
/// natisnjenimi etiketami. Število kosov ima svojo pot (gumb "Dodaj kos" na
/// naročilu).
class EditOrderScreen extends ConsumerStatefulWidget {
  const EditOrderScreen({super.key, required this.orderId});

  final String orderId;

  @override
  ConsumerState<EditOrderScreen> createState() => _EditOrderScreenState();
}

class _EditOrderScreenState extends ConsumerState<EditOrderScreen> {
  late WorkOrder _original;
  late OrderChannel _channel;
  late HandoverMode _handover;
  Customer? _customer;
  late DateTime _pickupDate;
  TimeOfDay? _pickupStart;
  TimeOfDay? _pickupEnd;
  DateTime? _deliveryAt;
  DateTime? _deliveryWindowEnd;
  DateTime? _dueAt;
  late double _deliveryFee;

  /// Izbrani Vnos / Iznos (po imenu). Že zapisana doplačila ohranijo svoj
  /// znesek, tudi če je lastnik cene v šifrantu medtem spremenil.
  late final Set<String> _orderExtraNames;
  final _search = TextEditingController();
  late final TextEditingController _notes;

  /// Naslov TEGA naročila; lahko je drugačen od naslova v profilu stranke.
  late final TextEditingController _address;
  bool _pickingCustomer = false;
  bool _showAllCustomers = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(repositoryProvider);
    final order = state.order(widget.orderId)!;
    _original = order;
    _channel = order.channel;
    _handover = order.handover;
    _customer = state.customer(order.customerId);
    _pickupDate = order.pickupAt ?? DateTime.now().add(const Duration(days: 1));
    final allDay = Fmt.isAllDay(order.pickupAt, order.pickupWindowEnd);
    _pickupStart = order.pickupAt == null || allDay
        ? null
        : TimeOfDay.fromDateTime(order.pickupAt!);
    _pickupEnd = order.pickupWindowEnd == null || allDay
        ? null
        : TimeOfDay.fromDateTime(order.pickupWindowEnd!);
    _deliveryAt = order.deliveryAt;
    _deliveryWindowEnd = order.deliveryWindowEnd;
    _dueAt = order.dueAt;
    _deliveryFee = order.deliveryFee;
    _orderExtraNames = {for (final e in order.orderExtras) e.name};
    _notes = TextEditingController(text: order.notes);
    _address = TextEditingController(text: order.customerAddress);
  }

  @override
  void dispose() {
    _search.dispose();
    _notes.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Uredi naročilo ${_original.number}')),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
        children: [
          const SectionHeader('Območje'),
          AppCard(
            child: DetailRow('Območje', _original.location.label),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4, left: 4),
            child: Text(
              'Območja po ustvarjanju naročila ni mogoče spremeniti.',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
          ),
          const SectionHeader('Način'),
          SegmentedButton<OrderChannel>(
            segments: [
              for (final c in OrderChannel.values)
                ButtonSegment(
                  value: c,
                  icon: Icon(AppIcons.forChannel(c), size: 16),
                  label: Text(c.short),
                ),
            ],
            selected: {_channel},
            onSelectionChanged: (s) => setState(() {
              _channel = s.first;
              if (_address.text.trim().isEmpty) {
                _address.text = _customer?.fullAddress ?? '';
              }
            }),
          ),
          const SectionHeader('Stranka'),
          _customerSection(),
          if (_channel != OrderChannel.dropoff) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _address,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Naslov za to naročilo',
              ),
            ),
          ],
          const SectionHeader('Termini'),
          _dates(),
          const SectionHeader(
            'Doplačila prevzema',
            subtitle: 'Vnos in iznos — tudi naknadno, če ju ob prevzemu '
                'nismo vpisali.',
          ),
          _orderExtras(),
          const SectionHeader('Opomba'),
          TextField(
            controller: _notes,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText:
                  'Npr. madež od vina na največji preprogi, zvonec ne dela …',
            ),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: AppColors.border)),
        ),
        child: SafeArea(
          top: false,
          child: FilledButton.icon(
            onPressed: _customer == null ? null : _submit,
            icon: const Icon(Icons.check),
            label: const Text('Shrani spremembe'),
          ),
        ),
      ),
    );
  }

  List<ExtraTemplate> _orderExtraTemplates() {
    final catalog = ref.read(repositoryProvider).extraTemplates;
    return [
      for (final f in fallbackOrderExtras) templateOrFallback(catalog, f),
    ];
  }

  AppliedExtra? _recorded(String name) {
    for (final e in _original.orderExtras) {
      if (e.name == name) return e;
    }
    return null;
  }

  Widget _orderExtras() {
    final templates = _orderExtraTemplates();
    return Row(
      children: [
        for (final t in templates) ...[
          if (t != templates.first) const SizedBox(width: 8),
          Expanded(
            child: SizedBox(
              height: 46,
              child: ChoiceTile(
                label: '${t.name} +'
                    '${formatExtraValue(_recorded(t.name)?.value ?? t.value, t)}',
                selected: _orderExtraNames.contains(t.name),
                onTap: () => setState(() {
                  if (!_orderExtraNames.remove(t.name)) {
                    _orderExtraNames.add(t.name);
                  }
                }),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _customerSection() {
    if (!_pickingCustomer && _customer != null) {
      final c = _customer!;
      return AppCard(
        child: Row(
          children: [
            CircleAvatar(
              radius: 20,
              backgroundColor: AppColors.primary.withValues(alpha: 0.12),
              child: Text(
                c.initials,
                style: const TextStyle(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.name,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    [c.phone, c.fullAddress]
                        .where((e) => e.isNotEmpty)
                        .join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            // Ime, telefon in naslov se urejajo na podrobnostih naročila;
            // tu je samo prava menjava na drugo stranko.
            TextButton(
              onPressed: () => setState(() => _pickingCustomer = true),
              child: const Text('Zamenjaj stranko'),
            ),
          ],
        ),
      );
    }

    final query = _search.text.trim().toLowerCase();
    final all = ref.watch(repositoryProvider).customers;
    final wantCompany = _channel == OrderChannel.b2b;
    final filtered = all
        .where((c) => c.isCompany == wantCompany)
        .where((c) =>
            query.isEmpty ||
            c.name.toLowerCase().contains(query) ||
            c.phone.replaceAll(' ', '').contains(query.replaceAll(' ', '')))
        .toList();
    final showList = query.isNotEmpty || _showAllCustomers;
    final matches = showList ? filtered : const <Customer>[];

    return Column(
      children: [
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: wantCompany
                ? 'Išči podjetje …'
                : 'Išči po imenu ali telefonu …',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: ClearTextButton(
              _search,
              onChanged: (_) => setState(() {}),
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (!showList && filtered.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _showAllCustomers = true),
              child: Text('Prikaži vse (${filtered.length})'),
            ),
          ),
          const SizedBox(height: 4),
        ],
        for (final c in matches) ...[
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            onTap: () => setState(() {
              _customer = c;
              _address.text = c.fullAddress;
              _pickingCustomer = false;
            }),
            child: Row(
              children: [
                Icon(
                  c.isCompany ? Icons.apartment : Icons.person_outline,
                  size: 18,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.name,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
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
                const Icon(Icons.add_circle_outline,
                    size: 20, color: AppColors.primary),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 4),
        OutlinedButton.icon(
          onPressed: _newCustomer,
          icon: const Icon(Icons.person_add_alt),
          label: Text(wantCompany ? 'Novo podjetje' : 'Nova stranka'),
        ),
      ],
    );
  }

  Future<void> _newCustomer() async {
    final created = await Navigator.push<Customer>(
      context,
      MaterialPageRoute(
        builder: (_) => CustomerFormScreen(
          initialType: _channel == OrderChannel.b2b
              ? CustomerType.company
              : CustomerType.private,
          initialName: _search.text.trim(),
        ),
      ),
    );
    if (created != null) {
      setState(() {
        _customer = created;
        _address.text = created.fullAddress;
        _pickingCustomer = false;
      });
    }
  }

  Widget _dates() {
    return AppCard(
      child: Column(
        children: [
          if (_channel != OrderChannel.dropoff) ...[
            const Text(
              'Prevzem pri stranki',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            PickupWindowPicker(
              date: _pickupDate,
              onDateChanged: (d) => setState(() => _pickupDate = d),
              start: _pickupStart,
              end: _pickupEnd,
              onWindowChanged: (start, end) => setState(() {
                _pickupStart = start;
                _pickupEnd = end;
              }),
            ),
            const SizedBox(height: 12),
            DeliveryFeeStepper(
              value: _deliveryFee,
              onChanged: (v) => setState(() => _deliveryFee = v),
            ),
            const Divider(height: 24),
          ],
          _dateTile(
            'Obljubljen rok',
            _dueAt,
            (d) => setState(() => _dueAt = d),
            icon: Icons.event_available_outlined,
          ),
          if (_handover == HandoverMode.weDeliver)
            ReturnTermTile(
              start: _deliveryAt,
              end: _deliveryWindowEnd,
              onChanged: (c) => setState(() {
                _deliveryAt = c.start;
                _deliveryWindowEnd = c.end;
              }),
            ),
          const Divider(height: 20),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Kdo poskrbi za vračilo?',
                  style: TextStyle(fontSize: 14),
                ),
              ),
              const SizedBox(width: 8),
              SegmentedButton<HandoverMode>(
                style: SegmentedButton.styleFrom(
                  textStyle: const TextStyle(fontSize: 12),
                ),
                segments: const [
                  ButtonSegment(
                    value: HandoverMode.customerCollects,
                    label: Text('Stranka'),
                  ),
                  ButtonSegment(
                    value: HandoverMode.weDeliver,
                    label: Text('Mi'),
                  ),
                ],
                selected: {_handover},
                onSelectionChanged: (s) =>
                    setState(() => _handover = s.first),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _dateTile(
    String label,
    DateTime? value,
    ValueChanged<DateTime?> onChanged, {
    required IconData icon,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: Icon(icon, size: 20, color: AppColors.textMuted),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      trailing: Text(
        value == null ? 'Izberi' : '${Fmt.date(value)} ${Fmt.time(value)}',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: value == null ? AppColors.textMuted : AppColors.primary,
        ),
      ),
      onTap: () async {
        final now = DateTime.now();
        final date = await showDatePicker(
          context: context,
          initialDate: value ?? now,
          firstDate: now.subtract(const Duration(days: 7)),
          lastDate: now.add(const Duration(days: 365)),
        );
        if (date == null || !mounted) return;
        final time = await showTimePicker(
          context: context,
          initialTime: TimeOfDay.fromDateTime(value ?? now),
        );
        onChanged(DateTime(
          date.year,
          date.month,
          date.day,
          time?.hour ?? 9,
          time?.minute ?? 0,
        ));
      },
    );
  }

  DateTime? get _pickupAt => _pickupStart == null
      ? null
      : DateTime(_pickupDate.year, _pickupDate.month, _pickupDate.day,
          _pickupStart!.hour, _pickupStart!.minute);

  DateTime? get _pickupWindowEnd => _pickupEnd == null
      ? null
      : DateTime(_pickupDate.year, _pickupDate.month, _pickupDate.day,
          _pickupEnd!.hour, _pickupEnd!.minute);

  void _submit() {
    final repo = ref.read(repositoryProvider.notifier);
    final includePickup = _channel != OrderChannel.dropoff;
    // Dan brez ure ostane dan brez ure (ne izgine ob urejanju).
    final allDay = _pickupStart == null &&
        Fmt.isAllDay(_original.pickupAt, _original.pickupWindowEnd);
    final slot = allDay ? allDaySlot(_pickupDate) : null;
    final pickupAt = includePickup ? (slot?.start ?? _pickupAt) : null;
    final pickupWindowEnd =
        includePickup ? (slot?.end ?? _pickupWindowEnd) : null;
    final deliveryAt =
        _handover == HandoverMode.weDeliver ? _deliveryAt : null;
    final deliveryWindowEnd = deliveryAt == null ? null : _deliveryWindowEnd;

    final templates = _orderExtraTemplates();
    final offered = {for (final t in templates) t.name};
    final orderExtras = [
      // Doplačila, ki jih ta zaslon ne ponuja, ostanejo, kot so.
      for (final e in _original.orderExtras)
        if (!offered.contains(e.name)) e,
      for (final t in templates)
        if (_orderExtraNames.contains(t.name))
          _recorded(t.name) ?? AppliedExtra.fromTemplate(t),
    ];

    final updated = _original.copyWith(
      channel: _channel,
      handover: _handover,
      customerId: _customer!.id,
      customerName: _customer!.name,
      customerPhone: _customer!.phone,
      customerAddress: _address.text.trim(),
      pickupAt: pickupAt,
      clearPickupAt: pickupAt == null,
      pickupWindowEnd: pickupWindowEnd,
      clearPickupWindowEnd: pickupWindowEnd == null,
      deliveryAt: deliveryAt,
      clearDeliveryAt: deliveryAt == null,
      deliveryWindowEnd: deliveryWindowEnd,
      clearDeliveryWindowEnd: deliveryWindowEnd == null,
      dueAt: _dueAt,
      clearDueAt: _dueAt == null,
      deliveryFee: _channel == OrderChannel.dropoff ? 0 : _deliveryFee,
      orderExtras: orderExtras,
      notes: _notes.text,
    );
    // _original je naročilo ob odprtju zaslona: shranijo se samo polja, ki jih
    // je uporabnik tu spremenil, ne pa vse, kar se je medtem spremenilo drugje.
    repo.updateOrder(updated, base: _original);
    Navigator.pop(context);
  }
}
