import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:go_router/go_router.dart';
import 'pages/calendar_page.dart';
import 'pages/detail_page.dart';
import 'pages/event_billing_page.dart';
import 'pages/invoice_uploader.dart';
import 'pages/passbook_uploader.dart';
import 'pages/payment_history_page.dart';
import 'pages/truck_order_form.dart';
import 'pages/usage_history_splitter_page.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'services/console_commands.dart';


/// アプリケーションのエントリーポイント。
///
/// Flutter バインディング、コンソールコマンド、Firebase、匿名認証を初期化した後、
/// [MyApp] を起動する。
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerConsoleCommands();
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
              initialCategory: state.uri.queryParameters['category'],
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
          path: 'usage-history-upload',
          builder: (BuildContext context, GoRouterState state) {
            return UsageHistorySplitterPage(
              initialOrderId: state.uri.queryParameters['orderId'],
              initialDate: state.uri.queryParameters['date'],
            );
          },
        ),
        GoRoute(
          path: 'payment-history',
          builder: (BuildContext context, GoRouterState state) {
            return const PaymentHistoryPage();
          },
        ),
        GoRoute(
          path: 'event-billing',
          builder: (BuildContext context, GoRouterState state) {
            return EventBillingPage(
              initialEventName: state.uri.queryParameters['event'],
              initialStartDate: state.uri.queryParameters['start'],
              initialEndDate: state.uri.queryParameters['end'],
              initialPreset: state.uri.queryParameters['preset'],
            );
          },
        ),
      ],
    ),
  ],
);

class MyApp extends StatelessWidget {
  /// [MyApp] ウィジェットを生成する。
  ///
  /// - [key]: ウィジェットツリー内で識別するためのキー。
  const MyApp({super.key});

  /// MaterialApp とテーマ・ルーティング設定を含むルートウィジェットを構築する。
  ///
  /// - [context]: ウィジェットのビルドコンテキスト。
  ///
  /// 戻り値: ルーティング設定済みの [MaterialApp] ウィジェット。
  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4F46E5),
      brightness: Brightness.light,
    );
    return MaterialApp.router(
      title: 'TruckManager',
      theme: ThemeData(
        colorScheme: colorScheme,
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF5F7FB),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: Color(0xFF0F172A),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 1,
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFF8FAFC),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF4F46E5), width: 1.5),
          ),
        ),
      ),
      routerConfig: _router,
    );
  }
}
