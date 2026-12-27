import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';

void main() {
  const unknown = AuthStatus.unknown;
  const signedIn = AuthStatus.authenticated;
  const signedOut = AuthStatus.unauthenticated;

  test('finding nobody signed in at launch is not a logout', () {
    expect(isLoginOrLogout(unknown, signedOut), isFalse);
  });

  test('real logins and logouts still count', () {
    expect(isLoginOrLogout(signedIn, signedOut), isTrue);
    expect(isLoginOrLogout(signedOut, signedIn), isTrue);
    expect(isLoginOrLogout(unknown, signedIn), isTrue);
    expect(isLoginOrLogout(signedIn, signedIn), isFalse);
  });
}
