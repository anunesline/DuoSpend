import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../design_system/duo_colors.dart';
import 'client_build.dart';

/// Blocks the app when `appConfig/minimumVersion.minBuild` is above this
/// build (A02/1B). This screen is only the visible half of the gate: the
/// Firestore rules refuse household writes from older builds even if this
/// screen is bypassed. Missing config, errors and offline never block here.
class MinimumVersionGate extends StatelessWidget {
  final Widget child;
  final FirebaseFirestore? firestore;
  final int clientBuild;

  const MinimumVersionGate({
    super.key,
    required this.child,
    this.firestore,
    this.clientBuild = kOrbitClientBuild,
  });

  @override
  Widget build(BuildContext context) {
    final reference = (firestore ?? FirebaseFirestore.instance)
        .collection(MinimumVersionConfig.collection)
        .doc(MinimumVersionConfig.document);
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: reference.snapshots(),
      builder: (context, snapshot) {
        final minBuild = snapshot.data?.data()?[MinimumVersionConfig.field];
        if (MinimumVersionConfig.blocks(minBuild, clientBuild: clientBuild)) {
          return const UpdateRequiredScreen();
        }
        return child;
      },
    );
  }
}

class UpdateRequiredScreen extends StatelessWidget {
  const UpdateRequiredScreen({super.key});

  @override
  Widget build(BuildContext context) => const Scaffold(
    backgroundColor: DuoColors.orbitBackground,
    body: SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.system_update_rounded,
                size: 48,
                color: DuoColors.orbitAccent,
              ),
              SizedBox(height: 16),
              Text(
                'Atualize o Orbit',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: DuoColors.orbitTextPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              SizedBox(height: 10),
              Text(
                'Esta versão do app não é mais compatível com os dados da casa. '
                'Instale a versão mais recente para continuar.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: DuoColors.orbitTextSecondary,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
