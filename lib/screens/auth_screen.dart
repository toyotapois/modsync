import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/cloud_service.dart';
import '../utils/auth_identity.dart';
import '../utils/cloud_errors.dart';
import '../widgets/common.dart';

enum _AuthMode { signIn, signUp }

/// Name + 4-digit PIN (+ invite code when signing up) screen.
///
/// The friendly credentials are mapped behind the scenes to
/// `<name>@modsync.local` / `<pin>_modsync` for Supabase Auth.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, required this.cloud});

  final CloudService cloud;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _name = TextEditingController();
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _invite = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  final FocusNode _inviteFocus = FocusNode();

  _AuthMode _mode = _AuthMode.signIn;
  bool _busy = false;
  String? _error;

  bool get _isSignUp => _mode == _AuthMode.signUp;

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    _invite.dispose();
    _pinFocus.dispose();
    _inviteFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_isSignUp) {
        await widget.cloud.signUp(
          username: _name.text,
          pin: _pin.text,
          inviteCode: _invite.text,
        );
      } else {
        await widget.cloud.signIn(username: _name.text, pin: _pin.text);
      }
      // On success AuthGate swaps this screen for the home shell.
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyCloudError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: colors.primaryContainer,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        size: 36,
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'ModSync',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Share mods with friends and install them straight into '
                    'your mod profiles.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SegmentedButton<_AuthMode>(
                              key: const ValueKey('auth-mode'),
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment<_AuthMode>(
                                  value: _AuthMode.signIn,
                                  icon: Icon(Icons.login),
                                  label: Text('Sign In'),
                                ),
                                ButtonSegment<_AuthMode>(
                                  value: _AuthMode.signUp,
                                  icon: Icon(Icons.person_add_alt_1_outlined),
                                  label: Text('Sign Up'),
                                ),
                              ],
                              selected: {_mode},
                              onSelectionChanged: _busy
                                  ? null
                                  : (selection) {
                                      setState(() {
                                        _mode = selection.first;
                                        _error = null;
                                      });
                                    },
                            ),
                            const SizedBox(height: 18),
                            TextFormField(
                              key: const ValueKey('auth-name'),
                              controller: _name,
                              enabled: !_busy,
                              maxLength: 20,
                              autocorrect: false,
                              enableSuggestions: false,
                              textInputAction: TextInputAction.next,
                              textCapitalization: TextCapitalization.none,
                              onFieldSubmitted: (_) => _pinFocus.requestFocus(),
                              validator: (value) =>
                                  usernameValidationMessage(value ?? ''),
                              decoration: const InputDecoration(
                                labelText: 'Name',
                                prefixText: '@',
                                helperText:
                                    '3-20 characters: letters, numbers, underscore.',
                                counterText: '',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              key: const ValueKey('auth-pin'),
                              controller: _pin,
                              focusNode: _pinFocus,
                              enabled: !_busy,
                              obscureText: true,
                              keyboardType: TextInputType.number,
                              maxLength: 4,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                                LengthLimitingTextInputFormatter(4),
                              ],
                              textInputAction: _isSignUp
                                  ? TextInputAction.next
                                  : TextInputAction.done,
                              onFieldSubmitted: (_) {
                                if (_isSignUp) {
                                  _inviteFocus.requestFocus();
                                } else {
                                  _submit();
                                }
                              },
                              validator: (value) =>
                                  pinValidationMessage(value ?? ''),
                              decoration: const InputDecoration(
                                labelText: '4-digit PIN',
                                helperText:
                                    'Works like a password. Keep it private.',
                                counterText: '',
                              ),
                            ),
                            if (_isSignUp) ...[
                              const SizedBox(height: 12),
                              TextFormField(
                                key: const ValueKey('auth-invite'),
                                controller: _invite,
                                focusNode: _inviteFocus,
                                enabled: !_busy,
                                autocorrect: false,
                                enableSuggestions: false,
                                maxLength: 32,
                                textCapitalization:
                                    TextCapitalization.characters,
                                textInputAction: TextInputAction.done,
                                onFieldSubmitted: (_) => _submit(),
                                validator: (value) {
                                  if (!_isSignUp) return null;
                                  return (value == null || value.trim().isEmpty)
                                      ? 'Enter the server invite code.'
                                      : null;
                                },
                                decoration: const InputDecoration(
                                  labelText: 'Server invite code',
                                  helperText:
                                      'Ask the ModSync admin for this code.',
                                  counterText: '',
                                ),
                              ),
                            ],
                            if (_error != null) ...[
                              const SizedBox(height: 14),
                              InlineMessage(
                                message: _error!,
                                isError: true,
                                icon: Icons.error_outline,
                              ),
                            ],
                            const SizedBox(height: 18),
                            FilledButton(
                              key: const ValueKey('auth-submit'),
                              onPressed: _busy ? null : _submit,
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(48),
                              ),
                              child: _busy
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Text(
                                      _isSignUp ? 'Create Account' : 'Sign In',
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'You stay signed in on this device until you tap Sign Out.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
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
