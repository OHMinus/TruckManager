import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:table_calendar/table_calendar.dart';
import 'package:go_router/go_router.dart';
import 'package:shared/capsules.dart' as model;
import '../services/firestore_service.dart';

class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key});

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

class _CalendarPageState extends State<CalendarPage> {
  final FirestoreService _firestoreService = FirestoreService();
  final NumberFormat _yenFormat = NumberFormat('#,###');

  CalendarFormat _calendarFormat = CalendarFormat.month;
  DateTime _focusedDay = DateTime.now();
  DateTime? _selectedDay;

  Map<DateTime, List<model.OrderCapsule>> _groupedOrders = {};
  List<model.OrderCapsule> _selectedEvents = [];
  int _unpaidTotalAmount = 0;
  int _unmatchedPaymentCount = 0;
  Map<model.State, int> _stateCounts = {};

  @override
  void initState() {
    super.initState();
    _selectedDay = _focusedDay;

    _firestoreService.getOrdersStream().listen(
      (orders) {
        if (mounted) {
          setState(() {
            _groupedOrders = _groupOrdersByDate(orders);
            _selectedEvents = _getEventsForDay(_selectedDay!);
            _recalculateSummary(orders);
          });
        }
      },
      onError: (error, stackTrace) {
        debugPrint('🔥 Firestore Stream Error: $error');
      },
    );

    _firestoreService.getUnmatchedPaymentCountStream().listen(
      (count) {
        if (mounted) {
          setState(() {
            _unmatchedPaymentCount = count;
          });
        }
      },
      onError: (error, stackTrace) {
        debugPrint('🔥 Firestore Unmatched Count Error: $error');
      },
    );
  }

  void _recalculateSummary(List<model.OrderCapsule> orders) {
    int unpaidSum = 0;
    final counts = <model.State, int>{
      for (final s in model.State.values) s: 0,
    };

    for (final order in orders) {
      counts[order.state] = (counts[order.state] ?? 0) + 1;
      if (order.state == model.State.unpaid) {
        final cleaned = order.price.replaceAll(RegExp(r'[^0-9\-]'), '');
        final amount = int.tryParse(cleaned);
        if (amount != null && amount > 0) {
          unpaidSum += amount;
        }
      }
    }

    _unpaidTotalAmount = unpaidSum;
    _stateCounts = counts;
  }

  Map<DateTime, List<model.OrderCapsule>> _groupOrdersByDate(List<model.OrderCapsule> orders) {
    Map<DateTime, List<model.OrderCapsule>> data = {};
    for (var order in orders) {
      if (order.date.isNotEmpty) {
        try {
          DateTime parsedDate = DateTime.parse(order.date);
          DateTime date = DateTime.utc(parsedDate.year, parsedDate.month, parsedDate.day);
          if (data[date] == null) data[date] = [];
          data[date]!.add(order);
        } catch (e) {
          debugPrint('Error parsing date: ${order.date}');
        }
      }
    }
    return data;
  }

  List<model.OrderCapsule> _getEventsForDay(DateTime day) {
    DateTime normalizedDay = DateTime.utc(day.year, day.month, day.day);
    return _groupedOrders[normalizedDay] ?? [];
  }

  Widget _buildDashboardSummaryCard() {
    final displayStates = [
      model.State.reserved,
      model.State.outset,
      model.State.unpaid,
      model.State.paid,
      if ((_stateCounts[model.State.unknown] ?? 0) > 0) model.State.unknown,
    ];

    Color colorForState(model.State state) {
      switch (state) {
        case model.State.reserved:
          return Colors.blue;
        case model.State.outset:
          return Colors.orange;
        case model.State.unpaid:
          return Colors.red;
        case model.State.paid:
          return Colors.green;
        case model.State.unknown:
          return Colors.grey;
      }
    }

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.payments_outlined,
                    size: 20, color: Colors.red.shade700),
                const SizedBox(width: 6),
                const Text(
                  '未払金合計:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '¥${_yenFormat.format(_unpaidTotalAmount)}',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: Colors.red.shade700,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => context.push('/payment-history'),
                  icon: const Icon(Icons.history, size: 18),
                  label: const Text('支払い履歴'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ...displayStates.map((s) {
                  final count = _stateCounts[s] ?? 0;
                  final color = colorForState(s);
                  final label = model.StateJp[s] ?? s.name;
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: color.withOpacity(0.4)),
                    ),
                    child: Text(
                      '$label: $count件',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                    ),
                  );
                }),
                InkWell(
                  onTap: () => context.push('/payment-history'),
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(16),
                      border:
                          Border.all(color: Colors.deepPurple.withOpacity(0.4)),
                    ),
                    child: Text(
                      '未照合: $_unmatchedPaymentCount件',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: Colors.deepPurple,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Order Calendar'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          TextButton.icon(
            onPressed: () => context.push('/passbook-upload'),
            icon: const Icon(Icons.menu_book),
            label: const Text('通帳照合'),
          ),
          TextButton.icon(
            onPressed: () {
              final targetDate =
                  DateFormat('yyyy-MM-dd').format(_selectedDay ?? _focusedDay);
              context.push('/truck-new?date=$targetDate');
            },
            icon: const Icon(Icons.add_circle_outline),
            label: const Text('予約追加'),
          ),
        ],
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton.extended(
            heroTag: 'truck_form_fab',
            onPressed: () {
              final targetDate =
                  DateFormat('yyyy-MM-dd').format(_selectedDay ?? _focusedDay);
              context.push('/truck-new?date=$targetDate&state=paid');
            },
            backgroundColor: Colors.indigo,
            foregroundColor: Colors.white,
            icon: const Icon(Icons.local_shipping),
            label: const Text('トラック領収書・更新'),
          ),
          const SizedBox(height: 12),
          FloatingActionButton.extended(
            heroTag: 'invoice_upload_fab',
            onPressed: () => context.push('/upload'),
            icon: const Icon(Icons.receipt_long),
            label: const Text('請求書アップロード'),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildDashboardSummaryCard(),
          TableCalendar<model.OrderCapsule>(
            firstDay: DateTime.utc(2020, 1, 1),
            lastDay: DateTime.utc(2030, 12, 31),
            focusedDay: _focusedDay,
            calendarFormat: _calendarFormat,
            eventLoader: _getEventsForDay,
            selectedDayPredicate: (day) {
              return isSameDay(_selectedDay, day);
            },
            onDaySelected: (selectedDay, focusedDay) {
              if (!isSameDay(_selectedDay, selectedDay)) {
                setState(() {
                  _selectedDay = selectedDay;
                  _focusedDay = focusedDay;
                  _selectedEvents = _getEventsForDay(selectedDay);
                });
              }
            },
            onFormatChanged: (format) {
              if (_calendarFormat != format) {
                setState(() {
                  _calendarFormat = format;
                });
              }
            },
            onPageChanged: (focusedDay) {
              _focusedDay = focusedDay;
            },
          ),
          const SizedBox(height: 8.0),
          Expanded(
            child: _selectedEvents.isEmpty
                ? const Center(child: Text('No orders for this day.'))
                : ListView.builder(
                    itemCount: _selectedEvents.length,
                    itemBuilder: (context, index) {
                      final order = _selectedEvents[index];
                      return Card(
                        margin: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 4.0),
                        child: ListTile(
                          leading: Icon(
                            order.isInvoice
                                ? Icons.receipt_long
                                : Icons.local_shipping,
                            color: order.isInvoice
                                ? Colors.teal
                                : Theme.of(context).colorScheme.primary,
                          ),
                          title: Text(order.objectName.isNotEmpty ? order.objectName : 'Unknown Event'),
                          subtitle: Text(
                            '${order.isInvoice ? (order.state == model.State.paid ? "領収書" : "請求書") : "トラック予約"} | Price: ${order.price} | State: ${model.StateJp[order.state] ?? order.state.name}',
                          ),
                          onTap: () {
                            context.go('/order/${order.id}');
                          },
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}