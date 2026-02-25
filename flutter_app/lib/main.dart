import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'firebase_options.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flutter Google Login Demo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepOrange),
        useMaterial3: true,
      ),
      home: const LoginPage(),
    );
  }
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  // Configure with your OAuth 2.0 Client ID from Google Cloud Console
  // For web: Get this from https://console.cloud.google.com/
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    clientId:'1045519295793-9ue622n8h5sg4ek3n6n2dtj1oh532571.apps.googleusercontent.com',
    scopes: ['email', 'profile'],
  );
  bool _isSigningIn = false;
  String? _errorMessage;

  Future<void> _saveUserToFirestore(GoogleSignInAccount account) async {
    try {
      // Verify account has an ID
      if (account.id.isEmpty) {
        debugPrint('Error: Google account ID is empty');
        return;
      }

      // Parse display name into first and last name
      final displayName = account.displayName ?? '';
      final nameParts = displayName.trim().split(' ');
      final firstName = nameParts.isNotEmpty ? nameParts.first : '';
      final lastName = nameParts.length > 1 ? nameParts.sublist(1).join(' ') : '';

      // Use Google account ID as document ID
      final userDoc = FirebaseFirestore.instance.collection('users').doc(account.id);

      debugPrint('Saving user to Firestore: ${account.id}');

      // Save or update user data
      await userDoc.set(
        {
          'firstName': firstName,
          'lastName': lastName,
          'email': account.email,
          'profilePicture': account.photoUrl ?? '',
          'groups': <String>[], // Empty list initially
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true), // Update if document already exists
      );

      debugPrint('User saved successfully to Firestore');
    } catch (e, stackTrace) {
      // Log error with stack trace for debugging
      debugPrint('Error saving user to Firestore: $e');
      debugPrint('Stack trace: $stackTrace');
      // Re-throw to show error to user
      rethrow;
    }
  }

  Future<void> _handleSignIn() async {
    setState(() {
      _isSigningIn = true;
      _errorMessage = null;
    });

    try {
      final account = await _googleSignIn.signIn();

      if (account == null) {
        // User cancelled the sign-in
        setState(() {
          _isSigningIn = false;
        });
        return;
      }

      // Save user to Firestore
      try {
        await _saveUserToFirestore(account);
      } catch (e) {
        // Show error but still allow sign-in
        debugPrint('Failed to save user to Firestore: $e');
        // You can optionally show a snackbar or error message here
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => HomePage(googleSignIn: _googleSignIn, account: account),
        ),
      );
    } catch (e) {
      setState(() {
        _errorMessage = 'Sign-in failed: $e';
        _isSigningIn = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(
                Icons.lock_outline,
                size: 80,
                color: Colors.deepOrange,
              ),
              const SizedBox(height: 24),
              const Text(
                'Welcome',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Sign in with your Google account to continue.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 32),
              if (_errorMessage != null) ...[
                Text(
                  _errorMessage!,
                  style: const TextStyle(color: Colors.red),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
              ],
              SizedBox(
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _isSigningIn ? null : _handleSignIn,
                  icon: const Icon(Icons.login),
                  label: Text(_isSigningIn ? 'Signing in...' : 'Sign in with Google'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.black87,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                    elevation: 2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomePage extends StatelessWidget {
  final GoogleSignIn googleSignIn;
  final GoogleSignInAccount account;

  const HomePage({
    super.key,
    required this.googleSignIn,
    required this.account,
  });

  Future<void> _signOut(BuildContext context) async {
    await googleSignIn.signOut();
    if (!context.mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginPage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Home'),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () => _signOut(context),
          ),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 36,
                backgroundImage:
                    account.photoUrl != null ? NetworkImage(account.photoUrl!) : null,
                child: account.photoUrl == null
                    ? const Icon(Icons.person, size: 40)
                    : null,
              ),
              const SizedBox(height: 16),
              Text(
                account.displayName ?? 'No name',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                account.email,
                style: const TextStyle(fontSize: 16),
              ),
              const SizedBox(height: 24),
              const Text(
                'You are now logged in with Google.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}





