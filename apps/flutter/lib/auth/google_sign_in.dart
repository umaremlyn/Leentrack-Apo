import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// The person cancelled, or Google could not sign them in. [message] is plain language for the screen.
class GoogleSignInProblem implements Exception {
  GoogleSignInProblem(this.message, {this.cancelled = false});
  final String message;
  final bool cancelled;
}

/// Gets a Google ID token for [serverClientId] (the WEB client id from the server's /auth/providers). The server, not the phone,
/// decides whether the token is genuine. Replaced in tests.
abstract class GoogleIdTokenSource {
  Future<String> idToken(String serverClientId);
}

class PluginGoogleIdTokenSource implements GoogleIdTokenSource {
  bool _ready = false;

  @override
  Future<String> idToken(String serverClientId) async {
    try {
      if (!_ready) {
        await GoogleSignIn.instance.initialize(serverClientId: serverClientId);
        _ready = true;
      }
      final account = await GoogleSignIn.instance.authenticate();
      final token = account.authentication.idToken;
      if (token == null || token.isEmpty) throw GoogleSignInProblem('Google did not return a sign-in token. Please try again.');
      return token;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) throw GoogleSignInProblem('Sign-in was cancelled.', cancelled: true);
      throw GoogleSignInProblem('Google sign-in did not work on this phone${e.description == null ? '' : ' (${e.description})'}. You can still sign in with your e-mail and password.');
    }
  }
}

final googleTokenSourceProvider = Provider<GoogleIdTokenSource>((ref) => PluginGoogleIdTokenSource());
