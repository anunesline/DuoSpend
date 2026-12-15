import 'package:firebase_auth/firebase_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

class AuthService {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final GoogleSignIn _googleSignIn = GoogleSignIn();

  User? get currentUser => _auth.currentUser;

  Stream<User?> get authStateChanges => _auth.authStateChanges();

  Future<User?> signInWithGoogle() async {
    try {
      print("1️⃣ Iniciando login Google...");

      final GoogleSignInAccount? googleUser =
          await _googleSignIn.signIn();

      if (googleUser == null) {
        print("❌ Usuário cancelou o login.");
        return null;
      }

      print("2️⃣ Conta Google selecionada.");

      final GoogleSignInAuthentication googleAuth =
          await googleUser.authentication;

      print("3️⃣ Token recebido.");

      final credential = GoogleAuthProvider.credential(
        accessToken: googleAuth.accessToken,
        idToken: googleAuth.idToken,
      );

      final UserCredential userCredential =
          await _auth.signInWithCredential(credential);

      print("4️⃣ Login Firebase realizado.");

      return userCredential.user;
    } catch (e, s) {
      print("🚨 ERRO AUTH SERVICE");
      print(e);
      print(s);

      throw Exception("Erro login Google: $e");
    }
  }

  Future<void> signOut() async {
    await _googleSignIn.signOut();
    await _auth.signOut();
  }
}
