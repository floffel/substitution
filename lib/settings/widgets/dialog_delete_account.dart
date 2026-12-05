import 'package:material_ui/material_ui.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:matrix/matrix.dart';
import 'package:provider/provider.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';
import '/auth/oidc_account.dart';
import '/shared/services/unified_push_service.dart';
import '/shared/services/apns_push_service.dart';

class DialogDeleteAccount extends StatefulWidget {
  const DialogDeleteAccount({super.key});

  @override
  State<DialogDeleteAccount> createState() => _DialogDeleteAccountState();
}

class _DialogDeleteAccountState extends State<DialogDeleteAccount> {
  bool _isDeleting = false;
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;

  /// Whether the account lives with a provider that has to be asked.
  OidcAccount _account = OidcAccount(null);

  @override
  void initState() {
    super.initState();
    _loadAccount();
  }

  Future<void> _loadAccount() async {
    final account = await OidcAccount.load(
      Provider.of<Client>(context, listen: false),
    );
    if (mounted) setState(() => _account = account);
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  /// Takes the user to the page that can deactivate their account, which on a
  /// server that delegated its authentication is not this one.
  Future<void> _openAccountProvider() async {
    final uri = _account.uriFor(OidcAccount.accountDeactivate);
    if (uri == null) return;
    try {
      await launchUrl(uri, webOnlyWindowName: '_blank');
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// What the user is about to lose, which is the same warning whichever way
  /// the account ends up being deleted.
  static List<Widget> _warnings() => const [
    Text(
      'Are you sure you want to permanently delete your account?',
      style: TextStyle(fontWeight: FontWeight.bold),
    ),
    SizedBox(height: 8),
    Text(
      'This action cannot be undone. All your posts, messages, and uploaded files will be requested to be erased from the server.',
    ),
  ];

  Future<void> _deleteAccount() async {
    final password = _passwordController.text;
    if (password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter your password.')),
      );
      return;
    }

    if (!mounted) return;

    setState(() {
      _isDeleting = true;
    });

    try {
      final client = Provider.of<Client>(context, listen: false);

      final authData = AuthenticationPassword(
        password: password,
        identifier: AuthenticationUserIdentifier(user: client.userID!),
      );

      // Call deactivateAccount, erase: true ensures all content from the user is marked for redaction
      await client.deactivateAccount(erase: true, auth: authData);

      // Ensure the internal state and the local SQLite database cache are cleared.
      // A gateway posting at a dead session is retried forever, so the pusher
      // goes away before the token does.
      await UnifiedPushService.stop(client);
      await ApnsPushService.stop(client);
      await client.logout();
      await client.database.clear();

      if (!mounted) return;

      // Navigate back to the intro page where the user can login again or close the app
      context.go('/');
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _isDeleting = false;
      });

      // Show error dialog
      showDialog(
        context: context,
        builder:
            (ctx) => AlertDialog(
              title: const Text('Error'),
              content: Text('Failed to delete account: $e'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_account.available) return _buildProviderDialog();

    return AlertDialog(
      title: const Text('Delete Account', style: TextStyle(color: Colors.red)),
      content:
          _isDeleting
              ? const SizedBox(
                height: 100,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(color: Colors.red),
                      SizedBox(height: 16),
                      Text('Deleting account data...'),
                    ],
                  ),
                ),
              )
              : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ..._warnings(),
                  const SizedBox(height: 16),
                  const Text('Enter your password to confirm:'),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _passwordController,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      border: const OutlineInputBorder(),
                      labelText: 'Password',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                        onPressed: () {
                          setState(() {
                            _obscurePassword = !_obscurePassword;
                          });
                        },
                      ),
                    ),
                  ),
                ],
              ),
      actions: [
        if (!_isDeleting) ...[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: _deleteAccount,
            child: const Text('Confirm Delete Account'),
          ),
        ],
      ],
    );
  }

  /// A server that delegates authentication has no password to type and does
  /// not serve the endpoint that would want one, so all this dialog can do is
  /// open the page that can deactivate the account (MSC4191).
  Widget _buildProviderDialog() {
    return AlertDialog(
      title: const Text('Delete Account', style: TextStyle(color: Colors.red)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ..._warnings(),
          const SizedBox(height: 16),
          Text('settings.account.provider.body'.tr()),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.red,
            foregroundColor: Colors.white,
          ),
          onPressed: _openAccountProvider,
          child: Text('settings.account.provider.button'.tr()),
        ),
      ],
    );
  }
}
