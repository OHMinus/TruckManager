import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:go_router/go_router.dart';
import 'pages/calendar_page.dart';
import 'pages/detail_page.dart';
import 'pages/invoice_uploader.dart';
import 'pages/passbook_uploader.dart';
import 'pages/payment_history_page.dart';
import 'pages/truck_order_form.dart';
import 'package:firebase_auth/firebase_auth.dart';


void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Using placeholders for FirebaseOptions so it compiles without a valid firebase_options.dart.
  // The user should replace these with actual credentials to use it online.
  try {
    await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: "AIzaSyCoxrOMad3zry3hlqS9ZGAvXLBNYJ9ZHQU",
        appId: "1:490940411719:web:88a3fa40939a2991dfa662",
        messagingSenderId: "490940411719",
        projectId: "cuwo-74f73",
      ),
    );
  } catch (e) {
    debugPrint('Firebase init failed: $e');
  }

  try {
    await FirebaseAuth.instance.signInAnonymously();
    print("Signed in with temporary account.");
  } on FirebaseAuthException catch (e) {
    switch (e.code) {
      case "operation-not-allowed":
        print("Anonymous auth hasn't been enabled for this project.");
        break;
      default:
        print("Unknown error.");
    }
  }

  runApp(const MyApp());
}

final GoRouter _router = GoRouter(
  routes: <RouteBase>[
    GoRoute(
      path: '/',
      builder: (BuildContext context, GoRouterState state) {
        return const CalendarPage();
      },
      routes: <RouteBase>[
        GoRoute(
          path: 'order/:id',
          builder: (BuildContext context, GoRouterState state) {
            return DetailPage(id: state.pathParameters['id']!);
          },
        ),
        GoRoute(
          path: 'upload',
          builder: (BuildContext context, GoRouterState state) {
            return InvoiceUploaderPage(
              initialOrderId: state.uri.queryParameters['orderId'],
              editOrderId: state.uri.queryParameters['editId'],
              initialDate: state.uri.queryParameters['date'],
              initialStateName: state.uri.queryParameters['state'],
            );
          },
        ),
        GoRoute(
          path: 'truck-new',
          builder: (BuildContext context, GoRouterState state) {
            return TruckOrderFormPage(
              initialOrderId: state.uri.queryParameters['orderId'],
              initialDate: state.uri.queryParameters['date'],
              initialObjectName: state.uri.queryParameters['objectName'],
              initialStateName: state.uri.queryParameters['state'],
            );
          },
        ),
        GoRoute(
          path: 'passbook-upload',
          builder: (BuildContext context, GoRouterState state) {
            return const PassbookUploaderPage();
          },
        ),
        GoRoute(
          path: 'payment-history',
          builder: (BuildContext context, GoRouterState state) {
            return const PaymentHistoryPage();
          },
        ),
      ],
    ),
  ],
);

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Order Manager',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
        useMaterial3: true,
      ),
      routerConfig: _router,
    );
  }
}
