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
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF8C6CFF)),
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
      backgroundColor: const Color(0xFFF6F2FF),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // App icon + gradient circle to match dashboard feel
                Container(
                  width: 80,
                  height: 80,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [
                        Color(0xFFB57CFF),
                        Color(0xFF8C6CFF),
                        Color(0xFFF38EFF),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: const Icon(
                    Icons.auto_awesome,
                    color: Colors.white,
                    size: 40,
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Welcome to Proof of Life',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Sign in with Google to see your groups and share your proof of life.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade700,
                  ),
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
                  height: 52,
                  child: ElevatedButton.icon(
                    onPressed: _isSigningIn ? null : _handleSignIn,
                    icon: const Icon(Icons.login),
                    label: Text(
                      _isSigningIn ? 'Signing in...' : 'Continue with Google',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8C6CFF),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(26),
                      ),
                      elevation: 0,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'By continuing you agree to our terms and privacy policy.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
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
    final displayName = account.displayName ?? '';
    final firstName = displayName.trim().isEmpty
        ? 'there'
        : displayName.trim().split(' ').first;

    return Scaffold(
      backgroundColor: const Color(0xFFF6F2FF),
      body: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top greeting row with avatar and name
                Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundImage: account.photoUrl != null
                          ? NetworkImage(account.photoUrl!)
                          : null,
                      child: account.photoUrl == null
                          ? const Icon(Icons.person, size: 28, color: Colors.white)
                          : null,
                      backgroundColor: const Color(0xFFB388FF),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Hi, $firstName',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          account.email,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.logout),
                      onPressed: () => _signOut(context),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // Gradient proof-of-life card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    gradient: const LinearGradient(
                      colors: [
                        Color(0xFFB57CFF),
                        Color(0xFF8C6CFF),
                        Color(0xFFF38EFF),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.2),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Icon(
                          Icons.photo_camera_outlined,
                          color: Colors.white,
                          size: 30,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Share your proof of life',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              "One photo, one moment — let them know you're here",
                              style: TextStyle(
                                color: Colors.white.withOpacity(0.9),
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 32),

                // "YOUR GROUPS" header row
                Row(
                  children: [
                    Text(
                      'YOUR GROUPS',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () {
                        // TODO: Navigate to groups list
                      },
                      child: const Text(
                        'See All',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF8C6CFF),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 32),

                // Empty state card
                Center(
                  child: Column(
                    children: [
                      Container(
                        width: 120,
                        height: 120,
                        decoration: BoxDecoration(
                          color: const Color(0xFFE6DAFF),
                          borderRadius: BorderRadius.circular(36),
                        ),
                        child: const Icon(
                          Icons.group_outlined,
                          size: 56,
                          color: Color(0xFF8C6CFF),
                        ),
                      ),
                      const SizedBox(height: 24),
                      const Text(
                        'No groups yet',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Create a group or join one with an invite code',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.grey.shade700,
                        ),
                      ),
                      const SizedBox(height: 24),
                      SizedBox(
                        width: 220,
                        height: 52,
                        child: ElevatedButton(
                          onPressed: () {
                            // TODO: Navigate to create/join group
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8C6CFF),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(26),
                            ),
                            elevation: 0,
                          ),
                          child: const Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.add, size: 22),
                              SizedBox(width: 8),
                              Text(
                                'Get Started',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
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
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: 0,
        onTap: (index) {
          // TODO: Implement navigation between Home, Groups, and Profile
        },
        selectedItemColor: const Color(0xFF8C6CFF),
        unselectedItemColor: Colors.grey.shade500,
        showUnselectedLabels: true,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.group_outlined),
            label: 'Groups',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}





