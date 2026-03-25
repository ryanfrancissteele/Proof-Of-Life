import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'firebase_options.dart';
import 'dart:io';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );
  runApp(const MyApp());
}

class SlidePageRoute extends PageRouteBuilder {
  final Widget page;
  final bool slideFromRight;

  SlidePageRoute({
    required this.page,
    required this.slideFromRight,
  }) : super(
          pageBuilder: (context, animation, secondaryAnimation) => page,
          transitionDuration: const Duration(milliseconds: 250),
          reverseTransitionDuration: const Duration(milliseconds: 250),
          transitionsBuilder: (
            context,
            animation,
            secondaryAnimation,
            child,
          ) {
            final beginOffset =
                slideFromRight ? const Offset(1, 0) : const Offset(-1, 0);

            final tween = Tween<Offset>(
              begin: beginOffset,
              end: Offset.zero,
            ).chain(
              CurveTween(curve: Curves.easeInOut),
            );

            return SlideTransition(
              position: animation.drive(tween),
              child: child,
            );
          },
        );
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
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    clientId:
        '1045519295793-9ue622n8h5sg4ek3n6n2dtj1oh532571.apps.googleusercontent.com',
    scopes: ['email', 'profile'],
  );

  bool _isSigningIn = false;
  String? _errorMessage;

  Future<void> _saveUserToFirestore(GoogleSignInAccount account) async {
    try {
      if (account.id.isEmpty) {
        debugPrint('Error: Google account ID is empty');
        return;
      }

      final userDoc =
          FirebaseFirestore.instance.collection('users').doc(account.id);

      final existingSnap = await userDoc.get();
      final existingData = existingSnap.data() ?? <String, dynamic>{};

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

      final Map<String, dynamic> payload = {
        'firstName': firstName,
        'lastName': lastName,
        'email': account.email,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (!existingSnap.exists) {
        payload['groups'] = <String>[];
        payload['profilePicture'] = account.photoUrl ?? '';
      }

      await userDoc.set(payload, SetOptions(merge: true));
      debugPrint('User saved successfully to Firestore');
    } catch (e, stackTrace) {
      debugPrint('Error saving user to Firestore: $e');
      debugPrint('Stack trace: $stackTrace');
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
        setState(() {
          _isSigningIn = false;
        });
        return;
      }

      try {
        await _saveUserToFirestore(account);
      } catch (e) {
        debugPrint('Failed to save user to Firestore: $e');
      }

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => HomePage(
            googleSignIn: _googleSignIn,
            account: account,
          ),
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

  void _goToGroups(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: GroupsPage(
          googleSignIn: googleSignIn,
          account: account,
        ),
        slideFromRight: true,
      ),
    );
  }

  void _goToProfile(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: ProfilePage(
          googleSignIn: googleSignIn,
          account: account,
        ),
        slideFromRight: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userDoc =
        FirebaseFirestore.instance.collection('users').doc(account.id);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDoc.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(child: CircularProgressIndicator()),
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

        final firstNameFromDb = (data?['firstName'] as String?)?.trim() ?? '';
        final lastNameFromDb = (data?['lastName'] as String?)?.trim() ?? '';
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
                    const SizedBox(height: 40),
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
                            'Get started',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Create a group or join one with an invite code to start sharing proof of life.',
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
                              onPressed: () => _goToGroups(context),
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
                                  Icon(Icons.arrow_forward, size: 22),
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
              if (index == 1) {
                _goToGroups(context);
              } else if (index == 2) {
                _goToProfile(context);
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
                activeIcon: Icon(Icons.group),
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

class GroupsPage extends StatelessWidget {
  final GoogleSignIn googleSignIn;
  final GoogleSignInAccount account;

  const GroupsPage({
    super.key,
    required this.googleSignIn,
    required this.account,
  });

  String _generateInviteCode({int length = 6}) {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final random = Random();

    return String.fromCharCodes(
      Iterable.generate(
        length,
        (_) => chars.codeUnitAt(random.nextInt(chars.length)),
      ),
    );
  }

  Future<void> _createGroup(BuildContext context) async {
    final controller = TextEditingController();

    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create Group'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            hintText: 'Enter group name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final name = controller.text.trim();
              if (name.isEmpty) return;

              final inviteCode = _generateInviteCode();

              try {
                final groupRef =
                    await FirebaseFirestore.instance.collection('groups').add({
                  'name': name,
                  'createdBy': account.id,
                  'createdAt': FieldValue.serverTimestamp(),
                  'inviteCode': inviteCode,
                });

                await FirebaseFirestore.instance
                    .collection('users')
                    .doc(account.id)
                    .set({
                  'groups': FieldValue.arrayUnion([groupRef.id]),
                }, SetOptions(merge: true));

                if (context.mounted) {
                  Navigator.pop(context);

                  showDialog(
                    context: context,
                    builder: (dialogContext) => AlertDialog(
                      title: const Text('Group Created'),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Share this invite code so others can join your group:',
                          ),
                          const SizedBox(height: 16),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF6F2FF),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: const Color(0xFFE6DAFF),
                              ),
                            ),
                            child: Text(
                              inviteCode,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 2,
                                color: Color(0xFF1D123D),
                              ),
                            ),
                          ),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: inviteCode),
                            );

                            if (dialogContext.mounted) {
                              ScaffoldMessenger.of(dialogContext).showSnackBar(
                                const SnackBar(
                                  content: Text('Invite code copied'),
                                ),
                              );
                            }
                          },
                          child: const Text('Copy Code'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(dialogContext),
                          child: const Text('Done'),
                        ),
                      ],
                    ),
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Error: $e')),
                  );
                }
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  Future<void> _joinGroup(BuildContext context) async {
    final controller = TextEditingController();

    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Join Group'),
        content: TextField(
          controller: controller,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            hintText: 'Enter invite code',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () async {
              final code = controller.text.trim().toUpperCase();
              if (code.isEmpty) return;

              try {
                final query = await FirebaseFirestore.instance
                    .collection('groups')
                    .where('inviteCode', isEqualTo: code)
                    .limit(1)
                    .get();

                if (query.docs.isEmpty) {
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Invalid invite code')),
                    );
                  }
                  return;
                }

                final groupDoc = query.docs.first;

                await FirebaseFirestore.instance
                    .collection('users')
                    .doc(account.id)
                    .set({
                  'groups': FieldValue.arrayUnion([groupDoc.id]),
                }, SetOptions(merge: true));

                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Joined group successfully')),
                  );
                }
              } catch (e) {
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Error: $e')),
                  );
                }
              }
            },
            child: const Text('Join'),
          ),
        ],
      ),
    );
  }

  Future<void> _leaveGroup(BuildContext context, String groupId) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Leave group?'),
            content: const Text('Are you sure you want to leave this group?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Leave'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed) return;

    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(account.id)
          .set({
        'groups': FieldValue.arrayRemove([groupId]),
      }, SetOptions(merge: true));

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Left group')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    }
  }

  void _openGroup(BuildContext context, String groupId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupDetailPage(
          googleSignIn: googleSignIn,
          account: account,
          groupId: groupId,
        ),
      ),
    );
  }

  void _goToHome(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: HomePage(
          googleSignIn: googleSignIn,
          account: account,
        ),
        slideFromRight: false,
      ),
    );
  }

  void _goToProfile(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: ProfilePage(
          googleSignIn: googleSignIn,
          account: account,
        ),
        slideFromRight: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userDoc =
        FirebaseFirestore.instance.collection('users').doc(account.id);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDoc.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.hasError) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(
              child: Text('Something went wrong loading your groups.'),
            ),
          );
        }

        final data = snapshot.data?.data();
        final groups = List<String>.from((data?['groups'] as List?) ?? []);

        return Scaffold(
          backgroundColor: const Color(0xFFF6F2FF),
          appBar: AppBar(
            backgroundColor: const Color(0xFFF6F2FF),
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: true,
            title: const Text(
              'Your Groups',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF1D123D),
              ),
            ),
          ),
          body: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: groups.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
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
                          'Create your first group or join one with an invite code.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 52,
                                child: ElevatedButton(
                                  onPressed: () => _createGroup(context),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF8C6CFF),
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                    elevation: 0,
                                  ),
                                  child: const Text(
                                    'Create Group',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SizedBox(
                                height: 52,
                                child: OutlinedButton(
                                  onPressed: () => _joinGroup(context),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: const Color(0xFF8C6CFF),
                                    side: const BorderSide(
                                      color: Color(0xFF8C6CFF),
                                      width: 1.4,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(26),
                                    ),
                                  ),
                                  child: const Text(
                                    'Join Group',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 52,
                              child: ElevatedButton.icon(
                                onPressed: () => _createGroup(context),
                                icon: const Icon(Icons.add),
                                label: const Text(
                                  'Create',
                                  style: TextStyle(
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
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: SizedBox(
                              height: 52,
                              child: OutlinedButton.icon(
                                onPressed: () => _joinGroup(context),
                                icon: const Icon(Icons.login),
                                label: const Text(
                                  'Join by Code',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF8C6CFF),
                                  side: const BorderSide(
                                    color: Color(0xFF8C6CFF),
                                    width: 1.4,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(26),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Expanded(
                        child: ListView.builder(
                          itemCount: groups.length,
                          itemBuilder: (context, index) {
                            final groupId = groups[index];

                            return FutureBuilder<
                                DocumentSnapshot<Map<String, dynamic>>>(
                              future: FirebaseFirestore.instance
                                  .collection('groups')
                                  .doc(groupId)
                                  .get(),
                              builder: (context, groupSnapshot) {
                                String title = 'Loading...';
                                String subtitle = groupId;

                                if (groupSnapshot.hasData &&
                                    groupSnapshot.data!.data() != null) {
                                  final groupData = groupSnapshot.data!.data()!;
                                  title =
                                      (groupData['name'] as String?)?.trim().isNotEmpty ==
                                              true
                                          ? (groupData['name'] as String).trim()
                                          : 'Unnamed Group';

                                  final inviteCode =
                                      groupData['inviteCode'] as String?;
                                  subtitle = inviteCode != null &&
                                          inviteCode.trim().isNotEmpty
                                      ? 'Code: $inviteCode'
                                      : groupId;
                                }

                                // return Card(
                                //   margin: const EdgeInsets.only(bottom: 12),
                                //   child: ListTile(
                                //     leading: const Icon(
                                //       Icons.group,
                                //       color: Color(0xFF8C6CFF),
                                //     ),
                                //     title: Text(title),
                                //     subtitle: Text(subtitle),
                                //     trailing: TextButton(
                                //       onPressed: () =>
                                //           _leaveGroup(context, groupId),
                                //       child: const Text(
                                //         'Leave Group',
                                //         style: TextStyle(
                                //           color: Color(0xFFE57373),
                                //           fontWeight: FontWeight.w600,
                                //         ),
                                //       ),
                                //     ),
                                //   ),
                                // );

                                return Card(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  child: ListTile(
                                    onTap: () => _openGroup(context, groupId),
                                    leading: const Icon(
                                      Icons.group,
                                      color: Color(0xFF8C6CFF),
                                    ),
                                    title: Text(title),
                                    subtitle: Text(subtitle),
                                    trailing: TextButton(
                                      onPressed: () => _leaveGroup(context, groupId),
                                      child: const Text(
                                        'Leave Group',
                                        style: TextStyle(
                                          color: Color(0xFFE57373),
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          ),
          bottomNavigationBar: BottomNavigationBar(
            currentIndex: 1,
            onTap: (index) {
              if (index == 0) {
                _goToHome(context);
              } else if (index == 2) {
                _goToProfile(context);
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
                activeIcon: Icon(Icons.group),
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

//individual groups' page class
class GroupDetailPage extends StatelessWidget {
  final GoogleSignIn googleSignIn;
  final GoogleSignInAccount account;
  final String groupId;

  const GroupDetailPage({
    super.key,
    required this.googleSignIn,
    required this.account,
    required this.groupId,
  });

  @override
  Widget build(BuildContext context) {
    final groupDoc =
        FirebaseFirestore.instance.collection('groups').doc(groupId);

    final membersStream = FirebaseFirestore.instance
        .collection('users')
        .where('groups', arrayContains: groupId)
        .snapshots();

    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day);
    final startOfTomorrow = startOfToday.add(const Duration(days: 1));

    final todaysPostsStream = FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: groupId)
        .where(
          'createdAt',
          isGreaterThanOrEqualTo: Timestamp.fromDate(startOfToday),
        )
        .where(
          'createdAt',
          isLessThan: Timestamp.fromDate(startOfTomorrow),
        )
        .orderBy('createdAt', descending: true)
        .snapshots();

    return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      future: groupDoc.get(),
      builder: (context, groupSnapshot) {
        if (groupSnapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (groupSnapshot.hasError ||
            !groupSnapshot.hasData ||
            !groupSnapshot.data!.exists ||
            groupSnapshot.data!.data() == null) {
          return Scaffold(
            backgroundColor: const Color(0xFFF6F2FF),
            appBar: AppBar(
              backgroundColor: const Color(0xFFF6F2FF),
              elevation: 0,
              scrolledUnderElevation: 0,
            ),
            body: const Center(
              child: Text('Could not load this group.'),
            ),
          );
        }

        final groupData = groupSnapshot.data!.data()!;
        final groupName = (groupData['name'] as String?)?.trim().isNotEmpty == true
            ? (groupData['name'] as String).trim()
            : 'Unnamed Group';
        final inviteCode = (groupData['inviteCode'] as String?) ?? 'No code';
        final createdBy = (groupData['createdBy'] as String?) ?? '';

        return Scaffold(
          backgroundColor: const Color(0xFFF6F2FF),
          appBar: AppBar(
            backgroundColor: const Color(0xFFF6F2FF),
            elevation: 0,
            scrolledUnderElevation: 0,
            title: Text(
              groupName,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF1D123D),
              ),
            ),
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => CreatePostPage(
                    groupId: groupId,
                    groupName: groupName,
                    account: account,
                  ),
                ),
              );
            },
            backgroundColor: const Color(0xFF8C6CFF),
            foregroundColor: Colors.white,
            icon: const Icon(Icons.add_a_photo_outlined),
            label: const Text('Post Today'),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        groupName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Invite code: $inviteCode',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                        future: createdBy.trim().isEmpty
                            ? null
                            : FirebaseFirestore.instance
                                .collection('users')
                                .doc(createdBy)
                                .get(),
                        builder: (context, creatorSnapshot) {
                          String creatorName = 'Unknown';

                          final data = creatorSnapshot.data?.data();
                          final firstName =
                              (data?['firstName'] as String?)?.trim() ?? '';
                          final lastName =
                              (data?['lastName'] as String?)?.trim() ?? '';
                          final combined =
                              [firstName, lastName].where((s) => s.isNotEmpty).join(' ');

                          if (combined.isNotEmpty) {
                            creatorName = combined;
                          }

                          if (creatorSnapshot.connectionState ==
                                  ConnectionState.waiting &&
                              createdBy.trim().isNotEmpty) {
                            creatorName = 'Loading...';
                          }

                          return Text(
                            'Created by: $creatorName',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        height: 44,
                        child: ElevatedButton.icon(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: inviteCode),
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Invite code copied'),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.copy),
                          label: const Text('Copy Invite Code'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF8C6CFF),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(22),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton.icon(
                          onPressed: () {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => GroupFeedPage(
                                  groupId: groupId,
                                  groupName: groupName,
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.dynamic_feed_outlined),
                          label: const Text(
                            'View Group Feed',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF8C6CFF),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(22),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 24),

                const Text(
                  'Members',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1D123D),
                  ),
                ),
                const SizedBox(height: 12),

                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: membersStream,
                  builder: (context, membersSnapshot) {
                    if (membersSnapshot.connectionState ==
                        ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    if (membersSnapshot.hasError) {
                      return const Text('Could not load members.');
                    }

                    final memberDocs = membersSnapshot.data?.docs ?? [];

                    if (memberDocs.isEmpty) {
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Text('No members found.'),
                      );
                    }

                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${memberDocs.length} member${memberDocs.length == 1 ? '' : 's'}',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey.shade700,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          ...memberDocs.map((memberDoc) {
                            final memberData = memberDoc.data();
                            final firstName =
                                (memberData['firstName'] as String?) ?? '';
                            final lastName =
                                (memberData['lastName'] as String?) ?? '';
                            final email =
                                (memberData['email'] as String?) ?? '';
                            final profilePicture =
                                (memberData['profilePicture'] as String?) ?? '';

                            final fullName = [firstName, lastName]
                                .where((part) => part.trim().isNotEmpty)
                                .join(' ')
                                .trim();

                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 22,
                                    backgroundColor:
                                        const Color(0xFFB388FF),
                                    backgroundImage: profilePicture.isNotEmpty
                                        ? NetworkImage(profilePicture)
                                        : null,
                                    child: profilePicture.isEmpty
                                        ? const Icon(
                                            Icons.person,
                                            color: Colors.white,
                                          )
                                        : null,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          fullName.isNotEmpty
                                              ? fullName
                                              : 'Unnamed User',
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        Text(
                                          email,
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: Colors.grey.shade700,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                      ),
                    );
                  },
                ),

                const SizedBox(height: 24),

                const Text(
                  "Today's Posts",
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF1D123D),
                  ),
                ),
                const SizedBox(height: 12),

                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: todaysPostsStream,
                  builder: (context, postsSnapshot) {
                    if (postsSnapshot.connectionState ==
                        ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator());
                    }

                    if (postsSnapshot.hasError) {
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Text(
                          'Could not load posts yet.',
                        ),
                      );
                    }

                    final postDocs = postsSnapshot.data?.docs ?? [];

                    if (postDocs.isEmpty) {
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const Text(
                          'No proof-of-life posts have been shared in this group today yet.',
                        ),
                      );
                    }

                    return Column(
                      children: postDocs.map((postDoc) {
                        final postData = postDoc.data();
                        final userName =
                            (postData['userName'] as String?) ?? 'Unknown user';
                        final caption =
                            (postData['caption'] as String?) ?? '';
                        final imageUrl =
                            (postData['imageUrl'] as String?) ?? '';

                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                userName,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (caption.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Text(
                                  caption,
                                  style: const TextStyle(fontSize: 14),
                                ),
                              ],
                              if (imageUrl.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(16),
                                  child: Image.network(
                                    imageUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (context, error, stackTrace) {
                                      return Container(
                                        height: 180,
                                        color: const Color(0xFFF6F2FF),
                                        alignment: Alignment.center,
                                        child: const Text('Could not load image'),
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class GroupFeedPage extends StatefulWidget {
  final String groupId;
  final String groupName;

  const GroupFeedPage({
    super.key,
    required this.groupId,
    required this.groupName,
  });

  @override
  State<GroupFeedPage> createState() => _GroupFeedPageState();
}

class _GroupFeedPageState extends State<GroupFeedPage> {
  late DateTime _selectedDay;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedDay = DateTime(now.year, now.month, now.day);
  }

  String _formatDayHeader(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    final cleanDate = DateTime(date.year, date.month, date.day);

    if (cleanDate == today) return 'Today';
    if (cleanDate == yesterday) return 'Yesterday';

    const months = [
      '',
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];

    return '${months[date.month]} ${date.day}, ${date.year}';
  }

  String _formatTime(DateTime date) {
    int hour = date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final suffix = hour >= 12 ? 'PM' : 'AM';

    hour = hour % 12;
    if (hour == 0) hour = 12;

    return '$hour:$minute $suffix';
  }

  Future<void> _pickDay() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDay,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );

    if (picked != null) {
      setState(() {
        _selectedDay = DateTime(picked.year, picked.month, picked.day);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final startOfSelectedDay = DateTime(
      _selectedDay.year,
      _selectedDay.month,
      _selectedDay.day,
    );

    final startOfNextDay = startOfSelectedDay.add(const Duration(days: 1));

    final feedStream = FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: widget.groupId)
        .where(
          'createdAt',
          isLessThan: Timestamp.fromDate(startOfNextDay),
        )
        .orderBy('createdAt', descending: true)
        .snapshots();

    return Scaffold(
      backgroundColor: const Color(0xFFF6F2FF),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF6F2FF),
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          '${widget.groupName} Feed',
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: Color(0xFF1D123D),
          ),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Starting from',
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.grey,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _formatDayHeader(_selectedDay),
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1D123D),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: _pickDay,
                    icon: const Icon(Icons.calendar_month_outlined),
                    label: const Text('Choose Day'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8C6CFF),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(22),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: feedStream,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (snapshot.hasError) {
                  return const Center(
                    child: Text('Could not load the group feed.'),
                  );
                }

                final docs = snapshot.data?.docs ?? [];

                if (docs.isEmpty) {
                  return const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        'No posts found for this group yet.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }

                final groupedPosts = <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
                final orderedDays = <String>[];

                for (final doc in docs) {
                  final data = doc.data();
                  final timestamp = data['createdAt'] as Timestamp?;
                  if (timestamp == null) continue;

                  final date = timestamp.toDate();
                  final dayKey = '${date.year}-${date.month}-${date.day}';

                  if (!groupedPosts.containsKey(dayKey)) {
                    groupedPosts[dayKey] = [];
                    orderedDays.add(dayKey);
                  }

                  groupedPosts[dayKey]!.add(doc);
                }

                return ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  itemCount: orderedDays.length,
                  itemBuilder: (context, index) {
                    final dayKey = orderedDays[index];
                    final dayPosts = groupedPosts[dayKey]!;
                    final firstTimestamp =
                        dayPosts.first.data()['createdAt'] as Timestamp;
                    final dayDate = firstTimestamp.toDate();

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(
                            _formatDayHeader(dayDate),
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1D123D),
                            ),
                          ),
                        ),
                        ...dayPosts.map((postDoc) {
                          final post = postDoc.data();
                          final userName =
                              (post['userName'] as String?) ?? 'Unknown user';
                          final caption = (post['caption'] as String?) ?? '';
                          final imageUrl = (post['imageUrl'] as String?) ?? '';
                          final timestamp = post['createdAt'] as Timestamp?;
                          final postedAt = timestamp?.toDate();

                          return Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.person,
                                      color: Color(0xFF8C6CFF),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        userName,
                                        style: const TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (postedAt != null)
                                      Text(
                                        _formatTime(postedAt),
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey.shade700,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                  ],
                                ),
                                if (caption.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Text(
                                    caption,
                                    style: const TextStyle(fontSize: 14),
                                  ),
                                ],
                                if (imageUrl.isNotEmpty) ...[
                                  const SizedBox(height: 12),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(18),
                                    child: Image.network(
                                      imageUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder:
                                          (context, error, stackTrace) {
                                        return Container(
                                          height: 180,
                                          color: const Color(0xFFF1EBFF),
                                          alignment: Alignment.center,
                                          child: const Text(
                                            'Could not load image',
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        }),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}


class CreatePostPage extends StatefulWidget {
  final String groupId;
  final String groupName;
  final GoogleSignInAccount account;

  const CreatePostPage({
    super.key,
    required this.groupId,
    required this.groupName,
    required this.account,
  });

  @override
  State<CreatePostPage> createState() => _CreatePostPageState();
}

class _CreatePostPageState extends State<CreatePostPage> {
  final TextEditingController _captionController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();

  File? _selectedImage;
  bool _isPosting = false;

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  String _promptDateKey(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  String _dailyPromptFor(DateTime date) {
    const prompts = [
      'Show us something that made you smile today.',
      'What does your day look like right now?',
      'Capture your current vibe in one photo.',
      'What is one small win from today?',
      'Take a photo of where you are right now.',
      'Show us what you are doing at this moment.',
      'What is something beautiful you noticed today?',
      'Share a snapshot of your routine.',
      'What are you working on today?',
      'Post a photo that proves you are out living life.',
      'What is one thing you are grateful for today?',
      'Show your favorite part of today so far.',
      'What is your current mood in photo form?',
      'Share a quiet moment from your day.',
      'What are you seeing right now?',
      'Take a photo of something meaningful today.',
      'Show us your current surroundings.',
      'What has your attention today?',
      'Post a moment that feels very “today.”',
      'What is one thing keeping you grounded today?',
    ];

    final startOfYear = DateTime(date.year, 1, 1);
    final dayOfYear = date.difference(startOfYear).inDays;
    return prompts[dayOfYear % prompts.length];
  }

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _imagePicker.pickImage(
      source: source,
      imageQuality: 85,
    );

    if (picked == null) return;

    setState(() {
      _selectedImage = File(picked.path);
    });
  }

  Future<String> _uploadImage(File file) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final fileName = '${widget.account.id}_$timestamp.jpg';

    final ref = FirebaseStorage.instance
        .ref()
        .child('posts')
        .child(widget.groupId)
        .child(fileName);

    await ref.putFile(file);
    return await ref.getDownloadURL();
  }

  Future<void> _submitPost() async {
    final caption = _captionController.text.trim();

    if (_selectedImage == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please choose a photo first.')),
      );
      return;
    }

    if (caption.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add a caption.')),
      );
      return;
    }

    setState(() {
      _isPosting = true;
    });

    try {
      final now = DateTime.now();
      final promptText = _dailyPromptFor(now);
      final promptDate = _promptDateKey(now);

      final imageUrl = await _uploadImage(_selectedImage!);

      await FirebaseFirestore.instance.collection('posts').add({
        'groupId': widget.groupId,
        'groupName': widget.groupName,
        'userId': widget.account.id,
        'userName':
            widget.account.displayName?.trim().isNotEmpty == true
                ? widget.account.displayName!.trim()
                : widget.account.email,
        'userEmail': widget.account.email,
        'userPhotoUrl': widget.account.photoUrl ?? '',
        'caption': caption,
        'imageUrl': imageUrl,
        'prompt': promptText,
        'promptDate': promptDate,
        'createdAt': FieldValue.serverTimestamp(),
      });

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Post created successfully.')),
      );

      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _isPosting = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to post: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final todayPrompt = _dailyPromptFor(now);

    return Scaffold(
      backgroundColor: const Color(0xFFF6F2FF),
      appBar: AppBar(
        backgroundColor: const Color(0xFFF6F2FF),
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Create Post',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: Color(0xFF1D123D),
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.groupName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Today’s Prompt',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    todayPrompt,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            const Text(
              'Photo',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1D123D),
              ),
            ),
            const SizedBox(height: 12),

            Container(
              width: double.infinity,
              height: 260,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
              ),
              child: _selectedImage == null
                  ? Center(
                      child: Text(
                        'No photo selected yet',
                        style: TextStyle(color: Colors.grey.shade700),
                      ),
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(24),
                      child: Image.file(
                        _selectedImage!,
                        fit: BoxFit.cover,
                      ),
                    ),
            ),

            const SizedBox(height: 16),

            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 50,
                    child: OutlinedButton.icon(
                      onPressed: _isPosting
                          ? null
                          : () => _pickImage(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Camera'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF8C6CFF),
                        side: const BorderSide(
                          color: Color(0xFF8C6CFF),
                          width: 1.4,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 50,
                    child: OutlinedButton.icon(
                      onPressed: _isPosting
                          ? null
                          : () => _pickImage(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Gallery'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF8C6CFF),
                        side: const BorderSide(
                          color: Color(0xFF8C6CFF),
                          width: 1.4,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 24),

            const Text(
              'Caption',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Color(0xFF1D123D),
              ),
            ),
            const SizedBox(height: 12),

            TextField(
              controller: _captionController,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'Write a caption for today’s post...',
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.all(16),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide.none,
                ),
              ),
            ),

            const SizedBox(height: 28),

            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: _isPosting ? null : _submitPost,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF8C6CFF),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(26),
                  ),
                  elevation: 0,
                ),
                child: Text(
                  _isPosting ? 'Posting...' : 'Post to Group',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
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

  void _goToHome(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: HomePage(
          googleSignIn: widget.googleSignIn,
          account: widget.account,
        ),
        slideFromRight: false,
      ),
    );
  }

  void _goToGroups(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: GroupsPage(
          googleSignIn: widget.googleSignIn,
          account: widget.account,
        ),
        slideFromRight: false,
      ),
    );
  }

  Future<void> _saveProfile({
    required String firstName,
    required String lastName,
    required String? photoUrl,
  }) async {
    setState(() {
      _isSaving = true;
    });

    try {
      final userDoc =
          FirebaseFirestore.instance.collection('users').doc(widget.account.id);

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
              'This will remove your user record from the app. You can sign in again later to recreate it.',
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
              content: Text('Failed to delete account. Please try again later.'),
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
              onPressed: () => Navigator.of(context).pop(controller.text.trim()),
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
    final userDocRef =
        FirebaseFirestore.instance.collection('users').doc(widget.account.id);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDocRef.snapshots(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(child: CircularProgressIndicator()),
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

        final fullName = combinedName.isNotEmpty
            ? combinedName
            : (widget.account.displayName ?? '');

        final email = (data?['email'] as String?) ?? widget.account.email;
        final groupsCount =
            (data?['groups'] is List) ? (data?['groups'] as List).length : 0;
        const postsCount = 0;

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
                                          (context, error, stackTrace) => Center(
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
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await widget.googleSignIn.signOut();
                          if (!mounted) return;
                          Navigator.of(context).pushAndRemoveUntil(
                            MaterialPageRoute(
                              builder: (_) => const LoginPage(),
                            ),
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
                _goToHome(context);
              } else if (index == 1) {
                _goToGroups(context);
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


