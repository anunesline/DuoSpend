import 'package:flutter/material.dart';

import '../../../../core/design_system/duo_colors.dart';
import '../../../../core/di/app_dependency_container.dart';
import '../../../../core/services/auth/auth_service.dart';

class LoginPage extends StatefulWidget {
  final AppDependencyContainer dependencies;

  const LoginPage({super.key, required this.dependencies});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final AuthService _authService = AuthService();
  bool _loading = false;

  Future<void> _loginWithGoogle() async {
    if (_loading) return;

    setState(() => _loading = true);
    try {
      // AuthGate observes Firebase authStateChanges and opens the app
      // after Firebase confirms the authenticated session.
      await _authService.signInWithGoogle();
    } catch (error, stackTrace) {
      debugPrint('Erro ao realizar login Google: $error');
      debugPrintStack(stackTrace: stackTrace);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Não foi possível concluir o login. Tente novamente.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DuoColors.orbitBackground,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      color: DuoColors.orbitSurface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: DuoColors.orbitBorder),
                    ),
                    child: const Icon(
                      Icons.bubble_chart_rounded,
                      size: 42,
                      color: DuoColors.orbitAccent,
                    ),
                  ),
                  const SizedBox(height: 28),
                  const Text(
                    'ORBIT',
                    style: TextStyle(
                      color: DuoColors.orbitTextPrimary,
                      fontSize: 29,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Sua vida financeira, em equilíbrio.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: DuoColors.orbitTextSecondary,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 44),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: DuoColors.orbitSurface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: DuoColors.orbitBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Bem-vinda(o)',
                          style: TextStyle(
                            color: DuoColors.orbitTextPrimary,
                            fontSize: 21,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Entre para continuar de onde parou.',
                          style: TextStyle(
                            color: DuoColors.orbitTextSecondary,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 26),
                        SizedBox(
                          width: double.infinity,
                          height: 54,
                          child: FilledButton.icon(
                            onPressed: _loading ? null : _loginWithGoogle,
                            icon: _loading
                                ? const SizedBox(
                                    width: 19,
                                    height: 19,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: DuoColors.orbitTextPrimary,
                                    ),
                                  )
                                : const Icon(Icons.account_circle_outlined),
                            label: Text(
                              _loading ? 'Conectando...' : 'Continuar com Google',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: DuoColors.orbitAccent,
                              foregroundColor: DuoColors.orbitTextPrimary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
