import 'package:firebase_auth/firebase_auth.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/firebase_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.firebase});
  final FirebaseService firebase;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _signUp = false;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_signUp) {
        await widget.firebase.signUp(_name.text, _email.text, _password.text);
      } else {
        await widget.firebase.signIn(_email.text, _password.text);
      }
    } on FirebaseAuthException catch (e) {
      _error = e.message ?? e.code;
    } catch (e) {
      _error = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: AutofillGroup(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Icon(Icons.dns_outlined, size: 56),
                  const SizedBox(height: 8),
                  Text('Home NAS', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
                  const SizedBox(height: 24),
                  if (_signUp) ...[
                    TextField(
                      controller: _name,
                      decoration: const InputDecoration(labelText: 'Your name'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    decoration: const InputDecoration(labelText: 'Email'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    autofillHints: [_signUp ? AutofillHints.newPassword : AutofillHints.password],
                    decoration: const InputDecoration(labelText: 'Password'),
                    onSubmitted: (_) => _submit(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton(onPressed: _busy ? null : _submit, child: Text(_signUp ? 'Create account' : 'Sign in')),
                  TextButton(
                    onPressed: _busy ? null : () => setState(() => _signUp = !_signUp),
                    child: Text(_signUp ? 'I have an account' : 'New here? Create an account'),
                  ),
                  if (_signUp)
                    Text(
                      'The first account becomes the homeowner. Later accounts wait until the homeowner approves them.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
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

/// Signed in, but the homeowner hasn't approved this account yet (or blocked it).
class PendingScreen extends StatelessWidget {
  const PendingScreen({super.key, required this.firebase});
  final FirebaseService firebase;

  @override
  Widget build(BuildContext context) {
    final fb = firebase;
    final blocked = fb.role == Role.blocked;
    final missing = fb.role == Role.unknown;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(blocked ? Icons.block : Icons.hourglass_empty, size: 48),
              const SizedBox(height: 12),
              Text(
                blocked
                    ? 'This account was blocked by the homeowner.'
                    : missing
                    ? 'This account has no profile yet.'
                    : 'Waiting for the homeowner to approve ${fb.user?.email ?? 'this account'}.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              if (missing)
                FilledButton(onPressed: fb.createMissingProfile, child: const Text('Ask the homeowner for access')),
              TextButton(onPressed: fb.signOut, child: const Text('Sign out')),
            ],
          ),
        ),
      ),
    );
  }
}
