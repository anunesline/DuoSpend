import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../../core/di/app_dependency_container.dart';
import '../../../home/presentation/pages/home_page.dart';
import 'login_page.dart';

class AuthGate extends StatelessWidget {
  final AppDependencyContainer dependencies;

  const AuthGate({super.key, required this.dependencies});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      initialData: FirebaseAuth.instance.currentUser,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const _AuthLoadingScreen();
        }

        final user = snapshot.data;
        if (user == null) {
          return LoginPage(dependencies: dependencies);
        }

        return _AuthenticatedHome(
          key: ValueKey(user.uid),
          user: user,
          dependencies: dependencies,
        );
      },
    );
  }
}

class _AuthenticatedHome extends StatefulWidget {
  final User user;
  final AppDependencyContainer dependencies;

  const _AuthenticatedHome({
    super.key,
    required this.user,
    required this.dependencies,
  });

  @override
  State<_AuthenticatedHome> createState() => _AuthenticatedHomeState();
}

class _AuthenticatedHomeState extends State<_AuthenticatedHome> {
  late Future<void> _initialization;

  @override
  void initState() {
    super.initState();
    _startInitialization();
  }

  void _startInitialization() {
    _initialization = widget.dependencies.productBootstrap.initialize(
      userId: widget.user.uid,
    );
  }

  void _retryInitialization() {
    setState(_startInitialization);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(
      future: _initialization,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _AuthInitializationError(
            onRetry: _retryInitialization,
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const _AuthLoadingScreen(
            message: 'Preparando seu espaço...',
          );
        }

        return HomePage(
          walletContext: widget.dependencies.walletContext,
          shoppingController: widget.dependencies.shoppingController,
          consumerController: widget.dependencies.consumerController,
          purchaseController: widget.dependencies.purchaseController,
          productRepository: widget.dependencies.productRepository,
          householdRoutinesController:
              widget.dependencies.householdRoutinesController,
        );
      },
    );
  }
}

class _AuthLoadingScreen extends StatelessWidget {
  final String message;

  const _AuthLoadingScreen({this.message = 'Abrindo o Orbit...'});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF010210),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.bubble_chart_rounded,
                color: Color(0xFFA16FF0), size: 42),
            const SizedBox(height: 16),
            const Text(
              'ORBIT',
              style: TextStyle(
                color: Color(0xFFF9F5FD),
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: 4,
              ),
            ),
            const SizedBox(height: 22),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Color(0xFFA16FF0),
              ),
            ),
            const SizedBox(height: 14),
            Text(message,
                style: const TextStyle(color: Color(0xFFF5F3FC))),
          ],
        ),
      ),
    );
  }
}

class _AuthInitializationError extends StatelessWidget {
  final VoidCallback onRetry;

  const _AuthInitializationError({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF010210),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded,
                  color: Color(0xFFDEA256), size: 40),
              const SizedBox(height: 16),
              const Text(
                'Não foi possível preparar sua conta',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFFF9F5FD),
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Sua autenticação continua ativa. Tente novamente.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFFF5F3FC)),
              ),
              const SizedBox(height: 22),
              FilledButton(onPressed: onRetry, child: const Text('Tentar novamente')),
            ],
          ),
        ),
      ),
    );
  }
}
