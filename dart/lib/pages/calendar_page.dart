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

  CalendarFormat _calendarFormat = CalendarFormat.month;
  DateTime _focusedDay = DateTime.now();
  DateTime? _selectedDay;

  Map<DateTime, List<model.OrderCapsule>> _groupedOrders = {};
  List<model.OrderCapsule> _selectedEvents = [];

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
          });
        }
      },
      onError: (error, stackTrace) {
        debugPrint('🔥 Firestore Stream Error: $error');
      },
    );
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
                            '${order.isInvoice ? "請求書" : "トラック予約"} | Price: ${order.price} | State: ${model.StateJp[order.state] ?? order.state.name}',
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