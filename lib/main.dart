import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:smart_irrigation_app/data/services/auth_service.dart';
import 'package:smart_irrigation_app/data/services/firebase_service.dart';
import 'package:smart_irrigation_app/ui/core/theme.dart';
import 'package:smart_irrigation_app/ui/features/auth/views/login_view.dart';
import 'package:smart_irrigation_app/ui/features/dashboard/view_models/irrigation_view_model.dart';
import 'package:smart_irrigation_app/ui/features/dashboard/views/dashboard_view.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Set immersive dark status bar
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0B0F19),
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Initialize service & viewmodel
  final dataService = IrrigationDataService();
  final viewModel = IrrigationViewModel(dataService: dataService);
  final authService = AuthService(
    // Auth reads the live Firebase URL, so a URL entered in Settings
    // also enables Firebase sync of the hashed credentials.
    databaseUrlProvider: () => dataService.databaseUrl,
  );

  runApp(SmartIrrigationApp(viewModel: viewModel, authService: authService));
}

class SmartIrrigationApp extends StatefulWidget {
  final IrrigationViewModel viewModel;
  final AuthService authService;

  const SmartIrrigationApp({
    super.key,
    required this.viewModel,
    required this.authService,
  });

  @override
  State<SmartIrrigationApp> createState() => _SmartIrrigationAppState();
}

class _SmartIrrigationAppState extends State<SmartIrrigationApp> {
  late Future<bool> _loggedInFuture;

  @override
  void initState() {
    super.initState();
    _loggedInFuture = widget.authService.isLoggedIn;
  }

  void _handleLoggedIn() {
    setState(() {
      _loggedInFuture = Future.value(true);
    });
  }

  Future<void> _handleLogout() async {
    await widget.authService.logout();
    setState(() {
      _loggedInFuture = Future.value(false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Smart Soil',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: FutureBuilder<bool>(
        future: _loggedInFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Scaffold(
              backgroundColor: Color(0xFF0B0F19),
              body: Center(
                child: CircularProgressIndicator(color: Color(0xFF10B981)),
              ),
            );
          }
          if (snapshot.data == true) {
            return DashboardView(
              viewModel: widget.viewModel,
              onLogout: _handleLogout,
            );
          }
          return LoginView(
            authService: widget.authService,
            onLoggedIn: _handleLoggedIn,
          );
        },
      ),
    );
  }
}
