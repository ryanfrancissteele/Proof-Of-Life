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
      debugShowCheckedModeBanner: false,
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

      // Use Google account ID as document ID
      final userDoc = FirebaseFirestore.instance.collection('users').doc(account.id);

      final existingSnap = await userDoc.get();
      final existingData = existingSnap.data() ?? <String, dynamic>{};

      // Parse display name into first and last name (fallback if Firestore doesn't have them)
      final displayName = account.displayName ?? '';
      final nameParts = displayName.trim().split(' ');
      final parsedFirst = nameParts.isNotEmpty ? nameParts.first : '';
      final parsedLast =
          nameParts.length > 1 ? nameParts.sublist(1).join(' ') : '';

      final firstName =
          (existingData['firstName'] as String?)?.trim().isNotEmpty == true
              ? (existingData['firstName'] as String).trim()
              : parsedFirst;
      final lastName =
          (existingData['lastName'] as String?)?.trim().isNotEmpty == true
              ? (existingData['lastName'] as String).trim()
              : parsedLast;

      final profilePicture =
          (existingData['profilePicture'] as String?)?.isNotEmpty == true
              ? existingData['profilePicture'] as String
              : (account.photoUrl ?? '');

      final Map<String, dynamic> payload = {
        'firstName': firstName,
        'lastName': lastName,
        'email': account.email,
        'profilePicture': profilePicture,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      // Only set groups on first creation; don't overwrite existing groups.
      if (!existingSnap.exists) {
        payload['groups'] = <String>[];
      }

      debugPrint('Saving user to Firestore: ${account.id}');

      await userDoc.set(
        payload,
        SetOptions(merge: true),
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
    final userDoc = FirebaseFirestore.instance
        .collection('users')
        .doc(account.id);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDoc.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(
              child: CircularProgressIndicator(),
            ),
          );
        }

        if (snapshot.hasError) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(
              child: Text('Something went wrong loading your data.'),
            ),
          );
        }

        final data = snapshot.data?.data();

        final firstNameFromDb =
            (data?['firstName'] as String?)?.trim() ?? '';
        final lastNameFromDb =
            (data?['lastName'] as String?)?.trim() ?? '';
        final fullNameFromDb = [firstNameFromDb, lastNameFromDb]
            .where((part) => part.isNotEmpty)
            .join(' ')
            .trim();

        final displayName = fullNameFromDb.isNotEmpty
            ? fullNameFromDb
            : (account.displayName ?? '');
        final greetingFirstName = displayName.trim().isEmpty
            ? 'there'
            : displayName.trim().split(' ').first;

        final email = (data?['email'] as String?) ?? account.email;
        final photoUrl =
            (data?['profilePicture'] as String?) ?? account.photoUrl;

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
                          backgroundColor: const Color(0xFFB388FF),
                          child: ClipOval(
                            child: (photoUrl != null && photoUrl.isNotEmpty)
                                ? Image.network(
                                    photoUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder:
                                        (context, error, stackTrace) =>
                                            const Icon(
                                      Icons.person,
                                      size: 28,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(
                                    Icons.person,
                                    size: 28,
                                    color: Colors.white,
                                  ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Hi, $greetingFirstName',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              email,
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
              if (index == 2) {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ProfilePage(
                      googleSignIn: googleSignIn,
                      account: account,
                    ),
                  ),
                );
              }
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
      },
    );
  }
}

class ProfilePage extends StatefulWidget {
  final GoogleSignIn googleSignIn;
  final GoogleSignInAccount account;

  const ProfilePage({
    super.key,
    required this.googleSignIn,
    required this.account,
  });

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _isSaving = false;
  bool _isDeleting = false;

  String? _firstNameDraft;
  String? _lastNameDraft;
  String? _photoUrlDraft;

  Future<void> _saveProfile({
    required String firstName,
    required String lastName,
    required String? photoUrl,
  }) async {
    setState(() {
      _isSaving = true;
    });
    try {
      final userDoc = FirebaseFirestore.instance
          .collection('users')
          .doc(widget.account.id);
      try {
        await userDoc.set(
          {
            'firstName': firstName,
            'lastName': lastName,
            'profilePicture': photoUrl ?? '',
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
        // Clear draft state after successful save
        setState(() {
          _firstNameDraft = null;
          _lastNameDraft = null;
          _photoUrlDraft = null;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Profile updated'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Failed to save changes. Please try again.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Delete account?'),
            content: const Text(
              'This will remove your user record from the app. '
              'You can sign in again later to recreate it.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(true),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.red,
                ),
                child: const Text('Delete'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed) return;

    setState(() {
      _isDeleting = true;
    });
    try {
      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(widget.account.id)
            .delete();

        await widget.googleSignIn.signOut();

        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginPage()),
          (route) => false,
        );
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content:
                  Text('Failed to delete account. Please try again later.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDeleting = false;
        });
      }
    }
  }

  Future<void> _editPhotoUrl(String currentUrl) async {
    final controller = TextEditingController(text: currentUrl);
    try {
      final result = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Update profile photo'),
          content: TextField(
            controller: controller,
            decoration: const InputDecoration(
              labelText: 'Image URL',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(controller.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );

      if (result != null) {
        setState(() {
          _photoUrlDraft = result;
        });
      }
    } finally {
      controller.dispose();
    }
  }

  Future<void> _editName({
    required bool isFirstName,
    required String currentValue,
  }) async {
    final controller = TextEditingController(text: currentValue);
    final label = isFirstName ? 'First name' : 'Last name';

    try {
      final result = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Edit $label'),
          content: TextField(
            controller: controller,
            decoration: InputDecoration(labelText: label),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      );

      if (result != null) {
        setState(() {
          if (isFirstName) {
            _firstNameDraft = result;
          } else {
            _lastNameDraft = result;
          }
        });
      }
    } finally {
      controller.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final userDocRef = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.account.id);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDocRef.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(
              child: CircularProgressIndicator(),
            ),
          );
        }

        if (snapshot.hasError) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(
              child: Text('Something went wrong loading your profile.'),
            ),
          );
        }

        final data = snapshot.data?.data();

        final firstName =
            _firstNameDraft ?? (data?['firstName'] as String?) ?? '';
        final lastName =
            _lastNameDraft ?? (data?['lastName'] as String?) ?? '';
        final combinedName = [firstName, lastName]
            .where((part) => part.trim().isNotEmpty)
            .join(' ')
            .trim();
        final fullName =
            combinedName.isNotEmpty ? combinedName : (widget.account.displayName ?? '');
        final email = (data?['email'] as String?) ?? widget.account.email;
        final groupsCount =
            (data?['groups'] is List) ? (data?['groups'] as List).length : 0;
        const postsCount = 0; // stub for now

        final photoUrl = _photoUrlDraft ??
            (data?['profilePicture'] as String?) ??
            widget.account.photoUrl;

        final initial = (fullName.isNotEmpty
                ? fullName[0]
                : (email.isNotEmpty ? email[0] : 'U'))
            .toUpperCase();

        return Scaffold(
          backgroundColor: const Color(0xFFF6F2FF),
          body: SafeArea(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 24),

                    // Big avatar + name + email
                    Center(
                      child: Column(
                        children: [
                          Container(
                            width: 160,
                            height: 160,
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
                            child: ClipOval(
                              child: photoUrl != null && photoUrl.isNotEmpty
                                  ? Image.network(
                                      photoUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder:
                                          (context, error, stackTrace) =>
                                              Center(
                                        child: Text(
                                          initial,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 52,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    )
                                  : Center(
                                      child: Text(
                                        initial,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 52,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            fullName.isNotEmpty ? fullName : 'No name',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1D123D),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            email,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey.shade700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () => _editPhotoUrl(photoUrl ?? ''),
                            child: const Text(
                              'Change photo',
                              style: TextStyle(
                                color: Color(0xFF8C6CFF),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 32),

                    // Stats cards
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 110,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              gradient: const LinearGradient(
                                colors: [
                                  Color(0xFFE6DAFF),
                                  Color(0xFFF4EEFF),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '$groupsCount',
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF6D4AFF),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Groups',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Container(
                            height: 110,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(24),
                              gradient: const LinearGradient(
                                colors: [
                                  Color(0xFFFFE4EC),
                                  Color(0xFFFFF0F4),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  '$postsCount',
                                  style: const TextStyle(
                                    fontSize: 28,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFE57373),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Posts',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 32),

                    // Account card
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.75),
                        borderRadius: BorderRadius.circular(28),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.03),
                            blurRadius: 16,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Account',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1D123D),
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'First name',
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  firstName.isNotEmpty
                                      ? firstName
                                      : 'Add first name',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                    color: firstName.isNotEmpty
                                        ? const Color(0xFF1D123D)
                                        : Colors.grey.shade500,
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.edit_outlined,
                                  size: 20,
                                  color: Color(0xFF8C6CFF),
                                ),
                                onPressed: () => _editName(
                                  isFirstName: true,
                                  currentValue: firstName,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'Last name',
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  lastName.isNotEmpty
                                      ? lastName
                                      : 'Add last name',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500,
                                    color: lastName.isNotEmpty
                                        ? const Color(0xFF1D123D)
                                        : Colors.grey.shade500,
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.edit_outlined,
                                  size: 20,
                                  color: Color(0xFF8C6CFF),
                                ),
                                onPressed: () => _editName(
                                  isFirstName: false,
                                  currentValue: lastName,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Email',
                            style: TextStyle(
                              fontSize: 13,
                              color: Colors.grey.shade600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              const Icon(
                                Icons.mail_outline,
                                size: 18,
                                color: Color(0xFF8C6CFF),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  email,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            height: 46,
                            child: ElevatedButton(
                              onPressed: _isSaving
                                  ? null
                                  : () => _saveProfile(
                                        firstName: firstName,
                                        lastName: lastName,
                                        photoUrl: photoUrl,
                                      ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF8C6CFF),
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                elevation: 0,
                              ),
                              child: Text(
                                _isSaving ? 'Saving...' : 'Save Changes',
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 24),

                    // Delete account button
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: OutlinedButton.icon(
                        onPressed: _isDeleting ? null : _deleteAccount,
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(
                            color: Color(0xFFE57373),
                            width: 1.4,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(26),
                          ),
                          foregroundColor: const Color(0xFFE57373),
                        ),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(
                          _isDeleting ? 'Deleting...' : 'Delete Account',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),

                    const SizedBox(height: 12),

                    // Log out button
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await widget.googleSignIn.signOut();
                          if (!mounted) return;
                          Navigator.of(context).pushAndRemoveUntil(
                            MaterialPageRoute(
                                builder: (_) => const LoginPage()),
                            (route) => false,
                          );
                        },
                        style: OutlinedButton.styleFrom(
                          backgroundColor: Colors.white,
                          side: const BorderSide(
                            color: Color(0xFFFFCDD2),
                            width: 1.4,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(26),
                          ),
                          foregroundColor: const Color(0xFFE57373),
                        ),
                        icon: const Icon(Icons.logout),
                        label: const Text(
                          'Log Out',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          bottomNavigationBar: BottomNavigationBar(
            currentIndex: 2,
            onTap: (index) {
              if (index == 0) {
                Navigator.of(context).pop();
              }
            },
            selectedItemColor: const Color(0xFF8C6CFF),
            unselectedItemColor: Colors.grey.shade500,
            showUnselectedLabels: true,
            items: const [
              BottomNavigationBarItem(
                icon: Icon(Icons.home_outlined),
                label: 'Home',
              ),
              BottomNavigationBarItem(
                icon: Icon(Icons.group_outlined),
                label: 'Groups',
              ),
              BottomNavigationBarItem(
                icon: Icon(Icons.person_outline),
                activeIcon: Icon(Icons.person),
                label: 'Profile',
              ),
            ],
          ),
        );
      },
    );
  }
}


