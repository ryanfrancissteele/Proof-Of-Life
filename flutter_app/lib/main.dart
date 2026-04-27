import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'firebase_options.dart';
import 'package:image_picker/image_picker.dart';
import 's3_storage_service.dart';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tz_data;

import 'gemini_daily_prompt.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
}

DateTime? _lastGroupAccessLossPopupAt;
DateTime? _lastSelfLeaveAt;
String? _lastSelfLeftGroupId;
String? _lastSelfLeaveUserId;

// ─── Notification Service ───────────────────────────────────────────────────

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  static const _channelId = 'proof_of_life_channel';
  static const _channelName = 'Proof of Life';
  static const _dailyNotifId = 1001;

  Future<void> init(String userId) async {
    tz_data.initializeTimeZones();
    await _initLocalPlugin();
    await _requestPermissions();
    await _initFCM(userId);
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
    FirebaseMessaging.onMessage.listen(_handleForegroundMessage);
  }

  Future<void> _initLocalPlugin() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _local.initialize(
      const InitializationSettings(android: android, iOS: ios),
    );

    const channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: 'Group activity and daily reminders',
      importance: Importance.high,
    );
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  Future<void> _requestPermissions() async {
    await _fcm.requestPermission(alert: true, badge: true, sound: true);
  }

  Future<void> _initFCM(String userId) async {
    final token = await _fcm.getToken();
    if (token != null) {
      await _saveTokenToFirestore(userId, token);
    }
    _fcm.onTokenRefresh
        .listen((newToken) => _saveTokenToFirestore(userId, newToken));
  }

  Future<void> _saveTokenToFirestore(String userId, String token) async {
    await FirebaseFirestore.instance
        .collection('users')
        .doc(userId)
        .set({'fcmToken': token}, SetOptions(merge: true));
  }

  void _handleForegroundMessage(RemoteMessage message) {
    final notification = message.notification;
    if (notification == null) return;
    _local.show(
      message.hashCode,
      notification.title,
      notification.body,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      ),
    );
  }

  Future<List<String>> _filterMutedMembers(
      String groupId, List<String> memberIds) async {
    if (memberIds.isEmpty) return memberIds;
    final docs = await Future.wait(
      memberIds.map(
        (id) => FirebaseFirestore.instance.collection('users').doc(id).get(),
      ),
    );
    return [
      for (var i = 0; i < memberIds.length; i++)
        if (!((docs[i].data()?['mutedGroups'] as List?)?.contains(groupId) ??
            false))
          memberIds[i]
    ];
  }

  Future<void> writeJoinNotifications({
    required String joiningUserId,
    required String joiningUserName,
    required String groupId,
    required String groupName,
    required List<String> existingMemberIds,
  }) async {
    if (existingMemberIds.isEmpty) return;
    final recipients = await _filterMutedMembers(groupId, existingMemberIds);
    if (recipients.isEmpty) return;
    final batch = FirebaseFirestore.instance.batch();
    final col = FirebaseFirestore.instance.collection('notifications');
    for (final memberId in recipients) {
      if (memberId == joiningUserId) continue;
      final doc = col.doc();
      batch.set(doc, {
        'toUserId': memberId,
        'fromUserId': joiningUserId,
        'fromName': joiningUserName,
        'type': 'member_joined',
        'groupId': groupId,
        'groupName': groupName,
        'read': false,
        'pushed': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  Future<void> writePostNotifications({
    required String postingUserId,
    required String postingUserName,
    required String groupId,
    required String groupName,
    required String postId,
    required String caption,
    required List<String> memberIds,
  }) async {
    if (memberIds.isEmpty) return;
    final recipients = await _filterMutedMembers(groupId, memberIds);
    if (recipients.isEmpty) return;
    final batch = FirebaseFirestore.instance.batch();
    final col = FirebaseFirestore.instance.collection('notifications');
    final preview =
        caption.length > 60 ? '${caption.substring(0, 60)}\u2026' : caption;
    for (final memberId in recipients) {
      if (memberId == postingUserId) continue;
      final doc = col.doc();
      batch.set(doc, {
        'toUserId': memberId,
        'fromUserId': postingUserId,
        'fromName': postingUserName,
        'type': 'new_post',
        'groupId': groupId,
        'groupName': groupName,
        'postId': postId,
        'postCaption': preview,
        'read': false,
        'pushed': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  Future<void> scheduleDailyReminder() async {
    await _local.cancel(_dailyNotifId);

    final now = tz.TZDateTime.now(tz.local);
    var scheduled =
        tz.TZDateTime(tz.local, now.year, now.month, now.day, 18, 0);
    if (scheduled.isBefore(now)) {
      scheduled = scheduled.add(const Duration(days: 1));
    }

    await _local.zonedSchedule(
      _dailyNotifId,
      'Time to post your proof of life \u{1F4F8}',
      "Your group is waiting \u2014 tap to share your moment for today.",
      scheduled,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(),
      ),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.time,
    );
  }

  Future<void> cancelDailyReminder() async {
    await _local.cancel(_dailyNotifId);
  }

  Future<void> writeLeadershipTransferNotification({
    required String newLeaderUserId,
    required String fromUserId,
    required String fromName,
    required String groupId,
    required String groupName,
  }) async {
    final recipients = await _filterMutedMembers(groupId, [newLeaderUserId]);
    if (recipients.isEmpty) return;
    await FirebaseFirestore.instance.collection('notifications').add({
      'toUserId': newLeaderUserId,
      'fromUserId': fromUserId,
      'fromName': fromName,
      'type': 'leadership_transfer',
      'groupId': groupId,
      'groupName': groupName,
      'read': false,
      'pushed': false,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> writeMemberLeftNotifications({
    required String leavingUserId,
    required String leavingUserName,
    required String groupId,
    required String groupName,
    required List<String> remainingMemberIds,
  }) async {
    if (remainingMemberIds.isEmpty) return;
    final recipients = await _filterMutedMembers(groupId, remainingMemberIds);
    if (recipients.isEmpty) return;
    final batch = FirebaseFirestore.instance.batch();
    final col = FirebaseFirestore.instance.collection('notifications');
    for (final memberId in recipients) {
      if (memberId == leavingUserId) continue;
      final doc = col.doc();
      batch.set(doc, {
        'toUserId': memberId,
        'fromUserId': leavingUserId,
        'fromName': leavingUserName,
        'type': 'member_left',
        'groupId': groupId,
        'groupName': groupName,
        'read': false,
        'pushed': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }
}

// ─── End Notification Service ────────────────────────────────────────────────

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
    const basePurple = Color(0xFF8C6CFF);
    const deepInk = Color(0xFF1D123D);
    return MaterialApp(
      title: 'Proof of Life',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: basePurple,
          brightness: Brightness.light,
          primary: basePurple,
          secondary: const Color(0xFFB57CFF),
        ),
        scaffoldBackgroundColor: Colors.transparent,
        textTheme: const TextTheme(
          displayLarge: TextStyle(
            fontSize: 44,
            height: 1.05,
            fontWeight: FontWeight.w800,
            color: deepInk,
            letterSpacing: -0.8,
          ),
          displayMedium: TextStyle(
            fontSize: 36,
            height: 1.08,
            fontWeight: FontWeight.w800,
            color: deepInk,
            letterSpacing: -0.5,
          ),
          headlineLarge: TextStyle(
            fontSize: 30,
            height: 1.12,
            fontWeight: FontWeight.w800,
            color: deepInk,
          ),
          headlineMedium: TextStyle(
            fontSize: 24,
            height: 1.15,
            fontWeight: FontWeight.w700,
            color: deepInk,
          ),
          titleLarge: TextStyle(
            fontSize: 20,
            height: 1.2,
            fontWeight: FontWeight.w700,
            color: deepInk,
          ),
          titleMedium: TextStyle(
            fontSize: 17,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: deepInk,
          ),
          bodyLarge: TextStyle(
            fontSize: 16,
            height: 1.35,
            fontWeight: FontWeight.w500,
            color: deepInk,
          ),
          bodyMedium: TextStyle(
            fontSize: 14,
            height: 1.4,
            color: deepInk,
          ),
          labelLarge: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
          labelMedium: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
          ),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          foregroundColor: deepInk,
          titleTextStyle: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: deepInk,
          ),
        ),
        cardTheme: CardThemeData(
          color: Colors.white.withValues(alpha: 0.82),
          shadowColor: const Color(0x241D123D),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: const BorderSide(color: Color(0xFFE6DAFF)),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white.withValues(alpha: 0.95),
          labelStyle: const TextStyle(
            color: deepInk,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
          hintStyle: TextStyle(
            color: deepInk.withValues(alpha: 0.45),
            fontSize: 14,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 17,
          ),
          floatingLabelStyle: const TextStyle(
            color: basePurple,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(18),
            borderSide: const BorderSide(color: Color(0xFFE6DAFF)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(18),
            borderSide: const BorderSide(color: basePurple, width: 1.6),
          ),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: basePurple,
            foregroundColor: Colors.white,
            elevation: 0,
            minimumSize: const Size.fromHeight(54),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: deepInk,
            backgroundColor: Colors.white.withValues(alpha: 0.65),
            minimumSize: const Size.fromHeight(54),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.1,
            ),
            side: const BorderSide(color: Color(0xFFE6DAFF)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
            ),
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: basePurple,
            textStyle: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        segmentedButtonTheme: SegmentedButtonThemeData(
          style: ButtonStyle(
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) {
                return const Color(0xFFECE4FF);
              }
              return Colors.white.withValues(alpha: 0.7);
            }),
            foregroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.selected)) return deepInk;
              return deepInk.withValues(alpha: 0.85);
            }),
            side: const WidgetStatePropertyAll(
              BorderSide(color: Color(0xFFD8C7FF), width: 1.3),
            ),
            textStyle: const WidgetStatePropertyAll(
              TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(28),
              ),
            ),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: deepInk.withValues(alpha: 0.92),
          contentTextStyle: const TextStyle(color: Colors.white),
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: Colors.transparent,
          selectedItemColor: basePurple,
          unselectedItemColor: Color(0xFF7D7597),
          elevation: 0,
          type: BottomNavigationBarType.fixed,
        ),
        useMaterial3: true,
      ),
      builder: (context, child) {
        return DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color(0xFFF8F5FF),
                Color(0xFFEDE4FF),
                Color(0xFFF8EEFF),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                top: -120,
                right: -120,
                child: Container(
                  width: 300,
                  height: 300,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [Color(0x66B57CFF), Color(0x00B57CFF)],
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: -120,
                left: -80,
                child: Container(
                  width: 280,
                  height: 280,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [Color(0x55F38EFF), Color(0x00F38EFF)],
                    ),
                  ),
                ),
              ),
              if (child != null) child,
            ],
          ),
        );
      },
      debugShowCheckedModeBanner: false,
      home: const AuthGate(),
    );
  }
}

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final AppAuth _auth;
  bool _notifInitialized = false;

  @override
  void initState() {
    super.initState();
    _auth = AppAuth()..init();
    _auth.addListener(_onAuthChanged);
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    _auth.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
    if (mounted) {
      final session = _auth.session;
      if (session != null && !_notifInitialized) {
        _notifInitialized = true;
        NotificationService.instance.init(session.userId);
        NotificationService.instance.scheduleDailyReminder();
      } else if (session == null) {
        _notifInitialized = false;
        NotificationService.instance.cancelDailyReminder();
      }
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _auth.session;
    if (_auth.isInitializing) {
      return const Scaffold(
        backgroundColor: Color(0xFFF6F2FF),
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (session == null) {
      return LoginPage(auth: _auth);
    }

    if (session.isPasswordUser && !session.isEmailVerified) {
      return VerifyEmailPage(auth: _auth, session: session);
    }

    return OnboardingGate(auth: _auth, session: session);
  }
}

class AppSession {
  final String userId;
  final String email;
  final String? photoUrl;
  final String provider; // "google" | "password"
  final GoogleSignIn? googleSignIn;
  final GoogleSignInAccount? googleAccount;
  final User? firebaseUser;

  const AppSession({
    required this.userId,
    required this.email,
    required this.provider,
    this.photoUrl,
    this.googleSignIn,
    this.googleAccount,
    this.firebaseUser,
  });

  bool get isPasswordUser => provider == 'password';
  bool get isEmailVerified =>
      !isPasswordUser || (firebaseUser?.emailVerified ?? false);

  Future<void> signOut() async {
    if (provider == 'google') {
      await googleSignIn?.signOut();
    }
    await FirebaseAuth.instance.signOut();
  }
}

class AppAuth extends ChangeNotifier {
  final GoogleSignIn _googleSignIn = GoogleSignIn(
    clientId:
        '1045519295793-9ue622n8h5sg4ek3n6n2dtj1oh532571.apps.googleusercontent.com',
    scopes: ['email', 'profile'],
  );

  StreamSubscription<User?>? _firebaseSub;
  StreamSubscription<GoogleSignInAccount?>? _googleSub;
  bool _isDisposed = false;
  int _authEventGeneration = 0;

  bool isInitializing = true;
  AppSession? session;

  void _safeNotify() {
    if (_isDisposed) return;
    notifyListeners();
  }

  void init() {
    _firebaseSub =
        FirebaseAuth.instance.authStateChanges().listen((user) async {
      final generation = ++_authEventGeneration;
      try {
        if (_isDisposed) return;
        bool isStaleEvent() =>
            _isDisposed ||
            generation != _authEventGeneration ||
            FirebaseAuth.instance.currentUser?.uid != user?.uid;
        if (user == null) {
          if (session != null) {
            session = null;
            _safeNotify();
          }
          return;
        }

        final email = (user.email ?? '').trim();
        final isGoogleUser =
            user.providerData.any((p) => p.providerId == 'google.com');
        session = AppSession(
          userId: user.uid,
          email: email,
          provider: isGoogleUser ? 'google' : 'password',
          firebaseUser: user,
          googleSignIn: isGoogleUser ? _googleSignIn : null,
          photoUrl: user.photoURL,
        );

        if (isGoogleUser) {
          final googleAccount = _googleSignIn.currentUser;
          await _saveGoogleUserToFirestore(
            user,
            googleAccount,
            isStaleEvent: isStaleEvent,
          );
        } else {
          await _ensurePasswordUserDoc(user, isStaleEvent: isStaleEvent);
        }
        if (isStaleEvent()) return;
        _safeNotify();
      } catch (e, st) {
        if (_isDisposed) return;
        debugPrint('Auth state handler failed: $e');
        debugPrint('$st');
      }
    });

    _googleSub = _googleSignIn.onCurrentUserChanged.listen((account) async {
      if (_isDisposed) return;
      if (account == null) {
        if (session?.provider == 'google') {
          session = null;
          _safeNotify();
        }
        return;
      }

      // Session + Firestore are driven by FirebaseAuth authStateChanges.
      // This listener tracks Google account linkage for sign-out and profile use.
      if (session?.provider == 'google') {
        session = AppSession(
          userId: session!.userId,
          email: session!.email,
          provider: 'google',
          googleSignIn: _googleSignIn,
          googleAccount: account,
          firebaseUser: session!.firebaseUser,
          photoUrl: session!.photoUrl ?? account.photoUrl,
        );
        _safeNotify();
      }
    });

    // Avoid auto-triggering web Google auth flows (One Tap/FedCM)
    // whenever the auth gate rebuilds (e.g., right after logout).
    // Users can still explicitly sign in via "Continue with Google".
    isInitializing = false;
    _safeNotify();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _firebaseSub?.cancel();
    _googleSub?.cancel();
    super.dispose();
  }

  Future<void> _saveGoogleUserToFirestore(
    User firebaseUser,
    GoogleSignInAccount? account,
    {required bool Function() isStaleEvent}
  ) async {
    if (isStaleEvent()) return;
    final userDoc =
        FirebaseFirestore.instance.collection('users').doc(firebaseUser.uid);

    final existingSnap = await userDoc.get();
    if (isStaleEvent()) return;
    final existingData = existingSnap.data() ?? <String, dynamic>{};

    final displayName = account?.displayName ?? firebaseUser.displayName ?? '';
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
      'email': (firebaseUser.email ?? '').trim(),
      'authProvider': 'google',
      'emailVerified': true,
      'updatedAt': FieldValue.serverTimestamp(),
    };

    if (!existingSnap.exists) {
      payload['groups'] = <String>[];
      payload['profilePicture'] = account?.photoUrl ?? firebaseUser.photoURL ?? '';
      payload['onboardingComplete'] =
          firstName.trim().isNotEmpty && lastName.trim().isNotEmpty;
      payload['createdAt'] = FieldValue.serverTimestamp();
    }

    if (isStaleEvent()) return;
    await userDoc.set(payload, SetOptions(merge: true));
  }

  Future<void> _ensurePasswordUserDoc(
    User user, {
    required bool Function() isStaleEvent,
  }) async {
    if (isStaleEvent()) return;
    final doc = FirebaseFirestore.instance.collection('users').doc(user.uid);
    final snap = await doc.get();
    if (isStaleEvent()) return;
    if (snap.exists) return;

    if (isStaleEvent()) return;
    await doc.set({
      'firstName': '',
      'lastName': '',
      'email': (user.email ?? '').trim(),
      'groups': <String>[],
      'profilePicture': user.photoURL ?? '',
      'authProvider': 'password',
      'emailVerified': user.emailVerified,
      'onboardingComplete': false,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> signInWithGoogle() async {
    try {
      final account = await _googleSignIn.signIn();
      if (account == null) return;
      final authn = await account.authentication;
      final idToken = authn.idToken;
      final accessToken = authn.accessToken;
      if ((idToken == null || idToken.isEmpty) &&
          (accessToken == null || accessToken.isEmpty)) {
        throw FirebaseAuthException(
          code: 'missing-google-auth-token',
          message: 'Google sign-in did not return usable auth tokens.',
        );
      }
      final credential = GoogleAuthProvider.credential(
        idToken: idToken,
        accessToken: accessToken,
      );
      await FirebaseAuth.instance.signInWithCredential(credential);
    } catch (e, st) {
      debugPrint('Google sign-in failed: $e');
      debugPrint('$st');
      rethrow;
    }
  }

  Future<void> signInWithEmail({
    required String email,
    required String password,
  }) async {
    await FirebaseAuth.instance.signInWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<void> signUpWithEmail({
    required String email,
    required String password,
  }) async {
    final cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
      email: email.trim(),
      password: password,
    );

    final user = cred.user;
    if (user == null) return;

    await user.sendEmailVerification();
    await _ensurePasswordUserDoc(user, isStaleEvent: () => _isDisposed);
    session = AppSession(
      userId: user.uid,
      email: (user.email ?? '').trim(),
      provider: 'password',
      firebaseUser: user,
      photoUrl: user.photoURL,
    );
    _safeNotify();
  }

  Future<void> resendVerificationEmail() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    await user.sendEmailVerification();
  }

  Future<void> refreshEmailVerification() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    await user.reload();
    final refreshed = FirebaseAuth.instance.currentUser;
    if (refreshed == null) return;

    session = AppSession(
      userId: refreshed.uid,
      email: (refreshed.email ?? '').trim(),
      provider: 'password',
      firebaseUser: refreshed,
      photoUrl: refreshed.photoURL,
    );

    await FirebaseFirestore.instance
        .collection('users')
        .doc(refreshed.uid)
        .set({
      'emailVerified': refreshed.emailVerified,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    _safeNotify();
  }

  Future<void> signOut() async {
    final current = session;
    session = null;
    _safeNotify();
    await current?.signOut();
  }
}

class VerifyEmailPage extends StatefulWidget {
  final AppAuth auth;
  final AppSession session;
  const VerifyEmailPage({super.key, required this.auth, required this.session});

  @override
  State<VerifyEmailPage> createState() => _VerifyEmailPageState();
}

class _VerifyEmailPageState extends State<VerifyEmailPage> {
  bool _busy = false;
  String? _msg;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              const Text(
                'Verify your email',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Text(
                'We sent a verification link to\n${widget.session.email}',
                style: TextStyle(fontSize: 14, color: Colors.grey.shade800),
              ),
              const SizedBox(height: 20),
              if (_msg != null) ...[
                Text(
                  _msg!,
                  style: TextStyle(
                    color: _msg!.toLowerCase().contains('verified')
                        ? const Color(0xFF1D123D)
                        : Colors.red,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const Spacer(),
              SizedBox(
                height: 52,
                child: ElevatedButton(
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() {
                            _busy = true;
                            _msg = null;
                          });
                          try {
                            await widget.auth.refreshEmailVerification();
                            final nowVerified =
                                widget.auth.session?.isEmailVerified == true;
                            setState(() {
                              _msg = nowVerified
                                  ? 'Email verified — continuing…'
                                  : 'Not verified yet. Please click the link in your inbox and try again.';
                            });
                          } catch (e) {
                            setState(() => _msg = 'Could not refresh: $e');
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8C6CFF),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
                    elevation: 0,
                  ),
                  child: Text(_busy ? 'Checking…' : 'I verified my email'),
                ),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() {
                          _busy = true;
                          _msg = null;
                        });
                        try {
                          await widget.auth.resendVerificationEmail();
                          setState(() => _msg = 'Verification email resent.');
                        } catch (e) {
                          setState(() => _msg = 'Could not resend: $e');
                        } finally {
                          if (mounted) setState(() => _busy = false);
                        }
                      },
                child: const Text('Resend email'),
              ),
              TextButton(
                onPressed: _busy ? null : () => widget.auth.signOut(),
                child: const Text('Sign out'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class OnboardingGate extends StatelessWidget {
  final AppAuth auth;
  final AppSession session;
  const OnboardingGate({super.key, required this.auth, required this.session});

  @override
  Widget build(BuildContext context) {
    final userDoc =
        FirebaseFirestore.instance.collection('users').doc(session.userId);

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: userDoc.snapshots(),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            backgroundColor: Color(0xFFF6F2FF),
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final data = snap.data?.data() ?? <String, dynamic>{};
        final onboardingComplete = data['onboardingComplete'] == true ||
            (((data['firstName'] as String?) ?? '').trim().isNotEmpty &&
                ((data['lastName'] as String?) ?? '').trim().isNotEmpty);

        if (!onboardingComplete) {
          return OnboardingPage(auth: auth, session: session);
        }

        return HomePage(session: session, auth: auth);
      },
    );
  }
}

class LoginPage extends StatefulWidget {
  final AppAuth auth;
  const LoginPage({super.key, required this.auth});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _isSigningIn = false;
  String? _errorMessage;

  Future<void> _handleSignIn() async {
    setState(() {
      _isSigningIn = true;
      _errorMessage = null;
    });

    try {
      await widget.auth.signInWithGoogle();
    } catch (e) {
      setState(() {
        _errorMessage = 'Sign-in failed: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSigningIn = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Stack(
          children: [
            Positioned(
              top: -120,
              right: -80,
              child: Container(
                width: 260,
                height: 260,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(0x22B57CFF),
                ),
              ),
            ),
            Positioned(
              bottom: -100,
              left: -70,
              child: Container(
                width: 220,
                height: 220,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(0x22F38EFF),
                ),
              ),
            ),
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 420),
                  padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.86),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(color: const Color(0xFFE6DAFF)),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x261D123D),
                        blurRadius: 24,
                        offset: Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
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
                      const SizedBox(height: 22),
                      const Text(
                        'Welcome to Proof of Life',
                        textAlign: TextAlign.left,
                        style: TextStyle(
                          fontSize: 30,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF1D123D),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Log in or sign up to share your moments and stay connected with your groups.',
                        textAlign: TextAlign.left,
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.grey.shade700,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (_errorMessage != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFF1F1),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: const Color(0xFFFFD6D6)),
                          ),
                          child: Text(
                            _errorMessage!,
                            style: const TextStyle(
                              color: Color(0xFFB3261E),
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.left,
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],
                      SizedBox(
                        height: 52,
                        child: ElevatedButton.icon(
                          onPressed: _isSigningIn ? null : _handleSignIn,
                          icon: const Icon(Icons.login),
                          label: Text(
                            _isSigningIn
                                ? 'Signing in...'
                                : 'Continue with Google',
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
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 52,
                        child: OutlinedButton.icon(
                          onPressed: _isSigningIn
                              ? null
                              : () {
                                  Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          EmailAuthPage(auth: widget.auth),
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.alternate_email),
                          label: const Text(
                            'Continue with Email',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF1D123D),
                            backgroundColor: const Color(0xFFF8F5FF),
                            side: const BorderSide(color: Color(0xFFE6DAFF)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(26),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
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
          ],
        ),
      ),
    );
  }
}

class EmailAuthPage extends StatefulWidget {
  final AppAuth auth;
  const EmailAuthPage({super.key, required this.auth});

  @override
  State<EmailAuthPage> createState() => _EmailAuthPageState();
}

class _EmailAuthPageState extends State<EmailAuthPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _isLogin = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  InputDecoration _fieldDecoration({
    required String label,
    required IconData icon,
  }) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, color: const Color(0xFF8C6CFF)),
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: const BorderSide(color: Color(0xFFE6DAFF)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: const BorderSide(color: Color(0xFF8C6CFF), width: 1.5),
      ),
    );
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    final confirm = _confirm.text;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      if (_isLogin) {
        await widget.auth.signInWithEmail(email: email, password: password);
        if (mounted) Navigator.of(context).pop();
      } else {
        if (password != confirm) {
          setState(() => _error = 'Passwords do not match.');
          return;
        }
        await widget.auth.signUpWithEmail(email: email, password: password);
        if (mounted) Navigator.of(context).pop();
      }
    } on FirebaseAuthException catch (e) {
      final code = e.code.toLowerCase();
      if (_isLogin &&
          (code == 'user-not-found' ||
              code == 'wrong-password' ||
              code == 'invalid-credential')) {
        setState(() {
          _error = code == 'user-not-found'
              ? 'No account found for that email.'
              : 'Incorrect email or password. If this email was originally used with Google, this account may not have a password. Try "Continue with Google" instead.';
        });

        if (code == 'user-not-found' && mounted) {
          await showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('No account found'),
              content: const Text(
                'Would you like to sign up with this email instead, or log in with Google?',
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    setState(() => _isLogin = false);
                  },
                  child: const Text('Sign up'),
                ),
                TextButton(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await widget.auth.signInWithGoogle();
                    if (mounted) Navigator.of(context).pop();
                  },
                  child: const Text('Use Google'),
                ),
              ],
            ),
          );
        }
      } else if (!_isLogin && code == 'email-already-in-use') {
        setState(() {
          _error = 'An account already exists for that email.';
          _isLogin = true;
        });
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
                content: Text('Account exists — please log in instead.')),
          );
        }
      } else {
        setState(() => _error = e.message ?? e.code);
      }
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(_isLogin ? 'Log in' : 'Sign up'),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 460),
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.84),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: const Color(0xFFE6DAFF)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x241D123D),
                    blurRadius: 20,
                    offset: Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _isLogin ? 'Welcome back' : 'Create your account',
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF1D123D),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _isLogin
                        ? 'Use your email and password to continue.'
                        : 'Use email to sign up, then verify your inbox.',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(height: 18),
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Log in')),
                      ButtonSegment(value: false, label: Text('Sign up')),
                    ],
                    selected: {_isLogin},
                    onSelectionChanged: _busy
                        ? null
                        : (s) => setState(() {
                              _isLogin = s.first;
                              _error = null;
                            }),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autofillHints: const [AutofillHints.email],
                    decoration: _fieldDecoration(
                      label: 'Email',
                      icon: Icons.alternate_email,
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _password,
                    obscureText: true,
                    autofillHints: const [AutofillHints.password],
                    decoration: _fieldDecoration(
                      label: 'Password',
                      icon: Icons.lock_outline,
                    ),
                  ),
                  if (!_isLogin) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _confirm,
                      obscureText: true,
                      decoration: _fieldDecoration(
                        label: 'Confirm password',
                        icon: Icons.verified_user_outlined,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  if (_error != null)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF1F1),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFFFD6D6)),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFB3261E),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _busy ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8C6CFF),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(26),
                        ),
                        elevation: 0,
                      ),
                      child: Text(
                        _busy
                            ? 'Please wait…'
                            : (_isLogin ? 'Log in' : 'Create account'),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            await widget.auth.signInWithGoogle();
                            if (mounted) Navigator.of(context).pop();
                          },
                    icon: const Icon(Icons.login),
                    label: const Text('Use Google instead'),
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

class OnboardingPage extends StatefulWidget {
  final AppAuth auth;
  final AppSession session;
  const OnboardingPage({super.key, required this.auth, required this.session});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  final _first = TextEditingController();
  final _last = TextEditingController();
  final ImagePicker _picker = ImagePicker();

  XFile? _picked;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _first.dispose();
    _last.dispose();
    super.dispose();
  }

  Future<String> _uploadProfilePicture(XFile file) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final key = 'profile-photos/${widget.session.userId}/$timestamp.jpg';
    final bytes = await file.readAsBytes();
    return S3StorageService.uploadBytes(
      bytes: bytes,
      key: key,
      contentType: 'image/jpeg',
    );
  }

  Future<void> _pickPicture() async {
    final picked =
        await _picker.pickImage(source: ImageSource.gallery, imageQuality: 85);
    if (picked == null) return;
    setState(() => _picked = picked);
  }

  Future<void> _finish() async {
    final firstName = _first.text.trim();
    final lastName = _last.text.trim();

    if (firstName.isEmpty || lastName.isEmpty) {
      setState(() => _error = 'Please enter your first and last name.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      String? photoUrl;
      if (_picked != null) {
        photoUrl = await _uploadProfilePicture(_picked!);
      }

      await FirebaseFirestore.instance
          .collection('users')
          .doc(widget.session.userId)
          .set({
        'firstName': firstName,
        'lastName': lastName,
        if (photoUrl != null) 'profilePicture': photoUrl,
        'onboardingComplete': true,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      setState(() => _error = 'Could not save: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              const Text(
                'Let’s set up your profile',
                style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Text(
                'This is how your friends will see you in groups.',
                style: TextStyle(fontSize: 14, color: Colors.grey.shade800),
              ),
              const SizedBox(height: 18),
              Center(
                child: InkWell(
                  borderRadius: BorderRadius.circular(60),
                  onTap: _saving ? null : _pickPicture,
                  child: Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(color: const Color(0xFFE6DAFF)),
                    ),
                    child: const Icon(Icons.add_a_photo_outlined,
                        color: Color(0xFF8C6CFF)),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _first,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'First name',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _last,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'Last name',
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(18)),
                ),
              ),
              const SizedBox(height: 14),
              if (_error != null)
                Text(
                  _error!,
                  style: const TextStyle(
                      color: Colors.red, fontWeight: FontWeight.w600),
                ),
              const Spacer(),
              SizedBox(
                height: 52,
                child: ElevatedButton(
                  onPressed: _saving ? null : _finish,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF8C6CFF),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(26)),
                    elevation: 0,
                  ),
                  child: Text(_saving ? 'Saving…' : 'Finish'),
                ),
              ),
              const SizedBox(height: 10),
              TextButton(
                onPressed: _saving ? null : () => widget.auth.signOut(),
                child: const Text('Sign out'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final AppSession session;
  final AppAuth auth;

  const HomePage({
    super.key,
    required this.session,
    required this.auth,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late StreamSubscription<QuerySnapshot> _unreadSub;
  int _unreadCount = 0;

  @override
  void initState() {
    super.initState();
    _unreadSub = FirebaseFirestore.instance
        .collection('notifications')
        .where('toUserId', isEqualTo: widget.session.userId)
        .where('read', isEqualTo: false)
        .snapshots()
        .listen((snap) {
      if (mounted) setState(() => _unreadCount = snap.docs.length);
    });
  }

  @override
  void dispose() {
    _unreadSub.cancel();
    super.dispose();
  }

  Future<void> _signOut(BuildContext context) async {
    await widget.auth.signOut();
    if (!context.mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthGate()),
      (route) => false,
    );
  }

  void _goToGroups(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: GroupsPage(
          session: widget.session,
          auth: widget.auth,
        ),
        slideFromRight: true,
      ),
    );
  }

  void _goToProfile(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: ProfilePage(
          session: widget.session,
          auth: widget.auth,
        ),
        slideFromRight: true,
      ),
    );
  }

  Future<void> _clearAllNotifications(List<String> docIds) async {
    if (docIds.isEmpty) return;
    final batch = FirebaseFirestore.instance.batch();
    for (final id in docIds) {
      batch.delete(
        FirebaseFirestore.instance.collection('notifications').doc(id),
      );
    }
    await batch.commit();
  }

  String _todayPromptDateKey() {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }

  Future<Set<String>> _postedTodayGroupIds(List<String> groupIds) async {
    if (groupIds.isEmpty) return <String>{};

    final postedGroupIds = <String>{};
    final promptDate = _todayPromptDateKey();

    for (var i = 0; i < groupIds.length; i += 30) {
      final groupChunk = groupIds.skip(i).take(30).toList();
      final snapshot = await FirebaseFirestore.instance
          .collection('posts')
          .where('userId', isEqualTo: widget.session.userId)
          .where('promptDate', isEqualTo: promptDate)
          .where('groupId', whereIn: groupChunk)
          .get();

      for (final doc in snapshot.docs) {
        final groupId = (doc.data()['groupId'] as String?)?.trim();
        if (groupId != null && groupId.isNotEmpty) {
          postedGroupIds.add(groupId);
        }
      }
    }

    return postedGroupIds;
  }

  Future<void> _openGroupFeed(BuildContext context, String groupId) async {
    final groupDoc =
        await FirebaseFirestore.instance.collection('groups').doc(groupId).get();
    final groupName = (groupDoc.data()?['name'] as String?) ?? 'Group';
    if (!context.mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupFeedPage(
          groupId: groupId,
          groupName: groupName,
          session: widget.session,
        ),
      ),
    );
  }

  Future<void> _openGroupFeedPicker(
      BuildContext context, List<String> groupIds) async {
    final groupDocs = await Future.wait(
      groupIds.map((id) =>
          FirebaseFirestore.instance.collection('groups').doc(id).get()),
    );
    if (!context.mounted) return;

    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Pick a group feed',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ...groupDocs.map((doc) {
                final name = (doc.data()?['name'] as String?) ?? 'Group';
                return ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE6DAFF),
                    child: Icon(Icons.groups_outlined, color: Color(0xFF8C6CFF)),
                  ),
                  title: Text(name),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => GroupFeedPage(
                          groupId: doc.id,
                          groupName: name,
                          session: widget.session,
                        ),
                      ),
                    );
                  },
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _startPost(BuildContext context, List<String> groupIds) async {
    if (groupIds.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Join a group first to share a post.')),
      );
      return;
    }

    final postedToday = await _postedTodayGroupIds(groupIds);
    if (!context.mounted) return;

    final unpostedGroups =
        groupIds.where((id) => !postedToday.contains(id)).toList();

    if (unpostedGroups.isEmpty) {
      if (groupIds.length == 1) {
        await _openGroupFeed(context, groupIds.first);
      } else {
        await _openGroupFeedPicker(context, groupIds);
      }
      return;
    }

    if (unpostedGroups.length == 1) {
      final groupDoc = await FirebaseFirestore.instance
          .collection('groups')
          .doc(unpostedGroups.first)
          .get();
      final groupName = (groupDoc.data()?['name'] as String?) ?? 'Group';
      if (!context.mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CreatePostPage(
            groupId: unpostedGroups.first,
            groupName: groupName,
            session: widget.session,
          ),
        ),
      );
      return;
    }

    // Multiple unposted groups: fetch names then show a picker
    final groupDocs = await Future.wait(
      unpostedGroups.map((id) =>
          FirebaseFirestore.instance.collection('groups').doc(id).get()),
    );
    if (!context.mounted) return;

    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 12),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Post to which group?',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ...groupDocs.map((doc) {
                final name = (doc.data()?['name'] as String?) ?? 'Group';
                return ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFE6DAFF),
                    child: Icon(Icons.group_outlined, color: Color(0xFF8C6CFF)),
                  ),
                  title: Text(name),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CreatePostPage(
                          groupId: doc.id,
                          groupName: name,
                          session: widget.session,
                        ),
                      ),
                    );
                  },
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final userDoc = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.session.userId);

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
            : (widget.session.googleAccount?.displayName ??
                widget.session.firebaseUser?.displayName ??
                '');

        final greetingFirstName = displayName.trim().isEmpty
            ? 'there'
            : displayName.trim().split(' ').first;

        final email = (data?['email'] as String?) ?? widget.session.email;
        final photoUrl =
            (data?['profilePicture'] as String?) ?? widget.session.photoUrl;
        final userGroups =
            ((data?['groups'] as List?)?.map((e) => e.toString()).toList()) ??
                <String>[];

        final notifQuery = FirebaseFirestore.instance
            .collection('notifications')
            .where('toUserId', isEqualTo: widget.session.userId)
            .orderBy('createdAt', descending: true)
            .limit(20);

        return Scaffold(
          backgroundColor: Colors.transparent,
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
                                ? SizedBox.expand(
                                    child: Image.network(
                                      photoUrl,
                                      fit: BoxFit.cover,
                                      errorBuilder:
                                          (context, error, stackTrace) =>
                                              const Icon(
                                        Icons.person,
                                        size: 28,
                                        color: Colors.white,
                                      ),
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
                    FutureBuilder<Set<String>>(
                      future: _postedTodayGroupIds(userGroups),
                      builder: (context, postedTodaySnap) {
                        final postedToday = postedTodaySnap.data ?? <String>{};
                        final unpostedGroups = userGroups
                            .where((id) => !postedToday.contains(id))
                            .toList();
                        final allPostedToday =
                            userGroups.isNotEmpty && unpostedGroups.isEmpty;
                        final oneGroupCompleted =
                            allPostedToday && userGroups.length == 1;
                        final allGroupsCompleted =
                            allPostedToday && userGroups.length > 1;

                        final cardTitle = allPostedToday
                            ? "You proved you're alive!"
                            : 'Share your proof of life';
                        final cardSubtitle = oneGroupCompleted
                            ? "Proof delivered and pulse confirmed. Now go see what your circle shared with you!"
                            : allGroupsCompleted
                                ? "Proof delivered across every circle - iconic. Tap to pick a group and see what everyone shared."
                                : (unpostedGroups.length < userGroups.length &&
                                        userGroups.length > 1)
                                    ? "Beautiful consistency. You still have ${unpostedGroups.length} ${unpostedGroups.length == 1 ? 'group' : 'groups'} left to share with today."
                                    : "One photo, one moment - let them know you're here";
                        final cardIcon = allPostedToday
                            ? Icons.celebration_outlined
                            : Icons.photo_camera_outlined;

                        return InkWell(
                          borderRadius: BorderRadius.circular(24),
                          onTap: () async {
                            if (allPostedToday) {
                              if (oneGroupCompleted) {
                                await _openGroupFeed(context, userGroups.first);
                              } else if (allGroupsCompleted) {
                                await _openGroupFeedPicker(context, userGroups);
                              }
                              return;
                            }
                            await _startPost(context, userGroups);
                          },
                          child: Container(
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
                                  child: Icon(
                                    cardIcon,
                                    color: Colors.white,
                                    size: 30,
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        cardTitle,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 20,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        cardSubtitle,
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
                        );
                      },
                    ),
                    // ── Recent Activity ────────────────────────────────────
                    StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: notifQuery.snapshots(),
                      builder: (context, notifSnap) {
                        if (!notifSnap.hasData ||
                            notifSnap.data!.docs.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        final docs = notifSnap.data!.docs;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 28),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text(
                                  'Recent Activity',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => _clearAllNotifications(
                                      docs.map((d) => d.id).toList()),
                                  child: Text(
                                    'Clear all',
                                    style: TextStyle(
                                      color: Colors.grey.shade600,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            ...docs.map(
                              (doc) => _NotificationTile(
                                doc: doc,
                                session: widget.session,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    // ── Get Started CTA or Recent Posts ───────────────────
                    if (userGroups.isEmpty) ...[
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
                    ] else ...[
                      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                        stream: FirebaseFirestore.instance
                            .collection('posts')
                            .where('groupId',
                                whereIn: userGroups.take(30).toList())
                            .orderBy('createdAt', descending: true)
                            .limit(20)
                            .snapshots(),
                        builder: (context, postsSnap) {
                          final posts = (postsSnap.data?.docs ?? [])
                              .where((d) =>
                                  d.data()['userId'] != widget.session.userId)
                              .toList();
                          if (posts.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 28),
                              const Text(
                                'Recent Posts',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 8),
                              ...posts.map(
                                (doc) => _RecentPostCard(
                                  doc: doc,
                                  session: widget.session,
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ],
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
            items: [
              BottomNavigationBarItem(
                icon: Badge(
                  isLabelVisible: _unreadCount > 0,
                  label: Text('$_unreadCount'),
                  child: const Icon(Icons.home_outlined),
                ),
                activeIcon: Badge(
                  isLabelVisible: _unreadCount > 0,
                  label: Text('$_unreadCount'),
                  child: const Icon(Icons.home),
                ),
                label: 'Home',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.group_outlined),
                activeIcon: Icon(Icons.group),
                label: 'Groups',
              ),
              const BottomNavigationBarItem(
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

// ─── Name helper ─────────────────────────────────────────────────────────────

/// Fetches the user's display name from Firestore (firstName + lastName),
/// falling back to auth displayName, then email.
Future<String> _resolveDisplayName(AppSession session) async {
  try {
    final doc = await FirebaseFirestore.instance
        .collection('users')
        .doc(session.userId)
        .get();
    final data = doc.data();
    final firstName = (data?['firstName'] as String?)?.trim() ?? '';
    final lastName = (data?['lastName'] as String?)?.trim() ?? '';
    final fullName =
        [firstName, lastName].where((p) => p.isNotEmpty).join(' ').trim();
    if (fullName.isNotEmpty) return fullName;
  } catch (_) {}
  final displayName = (session.googleAccount?.displayName ??
          session.firebaseUser?.displayName ??
          '')
      .trim();
  return displayName.isNotEmpty ? displayName : session.email;
}

// -------- Like helper function -----------------------------------------
Future<void> toggleLikeOnPost({
  required String postId,
  required String currentUserId,
}) async {
  final postRef = FirebaseFirestore.instance.collection('posts').doc(postId);

  await FirebaseFirestore.instance.runTransaction((transaction) async {
    final snapshot = await transaction.get(postRef);

    if (!snapshot.exists) return;

    final data = snapshot.data() as Map<String, dynamic>;
    final likedBy = List<String>.from((data['likedBy'] as List?) ?? []);
    final likeCount = (data['likeCount'] as int?) ?? 0;

    if (likedBy.contains(currentUserId)) {
      likedBy.remove(currentUserId);
      transaction.update(postRef, {
        'likedBy': likedBy,
        'likeCount': likeCount > 0 ? likeCount - 1 : 0,
      });
    } else {
      likedBy.add(currentUserId);
      transaction.update(postRef, {
        'likedBy': likedBy,
        'likeCount': likeCount + 1,
      });
    }
  });
}

// ------- reply helper function ---------------
Future<void> addReplyToPost({
  required String postId,
  required AppSession session,
  required String text,
  String? replyToReplyId,
  String? replyToUserId,
  String? replyToUserName,
}) async {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return;

  final replyUserName = await _resolveDisplayName(session);

  final normalizedReplyToReplyId =
      (replyToReplyId ?? '').trim().isNotEmpty ? replyToReplyId!.trim() : null;
  final normalizedReplyToUserId =
      (replyToUserId ?? '').trim().isNotEmpty ? replyToUserId!.trim() : null;
  final normalizedReplyToUserName = (replyToUserName ?? '').trim().isNotEmpty
      ? replyToUserName!.trim()
      : null;

  await FirebaseFirestore.instance
      .collection('posts')
      .doc(postId)
      .collection('replies')
      .add({
    'userId': session.userId,
    'userName': replyUserName,
    'userPhotoUrl': session.photoUrl ?? '',
    'profilePicture': session.photoUrl ?? '',
    'text': trimmed,
    if (normalizedReplyToReplyId != null) 'replyToReplyId': normalizedReplyToReplyId,
    if (normalizedReplyToUserId != null) 'replyToUserId': normalizedReplyToUserId,
    if (normalizedReplyToUserName != null)
      'replyToUserName': normalizedReplyToUserName,
    'createdAt': FieldValue.serverTimestamp(),
  });
}

// --- replies widget -----------
class PostRepliesSection extends StatefulWidget {
  final String postId;
  final AppSession session;

  const PostRepliesSection({
    super.key,
    required this.postId,
    required this.session,
  });

  @override
  State<PostRepliesSection> createState() => _PostRepliesSectionState();
}

class _PostRepliesSectionState extends State<PostRepliesSection> {
  final TextEditingController _replyController = TextEditingController();
  final FocusNode _replyFocusNode = FocusNode();
  bool _showReplies = false;
  bool _isSending = false;
  String? _replyToReplyId;
  String? _replyToUserId;
  String? _replyToUserName;

  @override
  void dispose() {
    _replyController.dispose();
    _replyFocusNode.dispose();
    super.dispose();
  }

  void _startReplyTo({
    required String replyId,
    required String userId,
    required String userName,
  }) {
    setState(() {
      _showReplies = true;
      _replyToReplyId = replyId;
      _replyToUserId = userId;
      _replyToUserName = userName;
    });
    _replyFocusNode.requestFocus();
  }

  void _clearReplyTo() {
    setState(() {
      _replyToReplyId = null;
      _replyToUserId = null;
      _replyToUserName = null;
    });
  }

  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  Future<void> _submitReply() async {
    final text = _replyController.text.trim();
    if (text.isEmpty) return;

    setState(() {
      _isSending = true;
    });

    try {
      await addReplyToPost(
        postId: widget.postId,
        session: widget.session,
        text: text,
        replyToReplyId: _replyToReplyId,
        replyToUserId: _replyToUserId,
        replyToUserName: _replyToUserName,
      );

      _replyController.clear();
      _clearReplyTo();

      if (mounted) {
        setState(() {
          _showReplies = true;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not send reply: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSending = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final repliesStream = FirebaseFirestore.instance
        .collection('posts')
        .doc(widget.postId)
        .collection('replies')
        .orderBy('createdAt', descending: false)
        .snapshots();

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: repliesStream,
      builder: (context, snapshot) {
        final replies = snapshot.data?.docs ?? [];
        final replyCount = replies.length;

        final replyingToName = (_replyToUserName ?? '').trim();

        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  TextButton.icon(
                    onPressed: () {
                      setState(() {
                        _showReplies = !_showReplies;
                      });
                    },
                    icon: Icon(
                      _showReplies
                          ? Icons.chat_bubble
                          : Icons.chat_bubble_outline,
                      size: 18,
                    ),
                    label: Text(
                      replyCount == 1 ? '1 reply' : '$replyCount replies',
                    ),
                  ),
                ],
              ),
              if (_showReplies) ...[
                if (replies.isNotEmpty)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8F5FF),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xFFE6DAFF)),
                    ),
                    child: Column(
                      children: (() {
                        // Build parent -> children adjacency list (in createdAt order)
                        final Map<String, QueryDocumentSnapshot<Map<String, dynamic>>>
                            byId = {
                          for (final d in replies) d.id: d,
                        };
                        final Map<String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>
                            childrenByParentId = {};

                        for (final d in replies) {
                          final data = d.data();
                          final parentId =
                              (data['replyToReplyId'] as String?)?.trim() ?? '';
                          if (parentId.isEmpty) continue;
                          (childrenByParentId[parentId] ??= []).add(d);
                        }

                        final topLevel = replies.where((d) {
                          final parentId =
                              (d.data()['replyToReplyId'] as String?)?.trim() ??
                                  '';
                          if (parentId.isEmpty) return true;
                          // If parent isn't present (deleted / not loaded), treat as top-level.
                          return !byId.containsKey(parentId);
                        }).toList();

                        Widget buildReplyTile(
                          QueryDocumentSnapshot<Map<String, dynamic>> replyDoc, {
                          required int depth,
                        }) {
                          final reply = replyDoc.data();
                          final replyId = replyDoc.id;
                          final replyUserId = (reply['userId'] as String?) ?? '';
                          final userName =
                              (reply['userName'] as String?) ?? 'Someone';
                          final userPhotoUrl =
                              ((reply['userPhotoUrl'] as String?) ??
                                      (reply['profilePicture'] as String?) ??
                                      '')
                                  .trim();
                          final text = (reply['text'] as String?) ?? '';
                          final replyToUserName =
                              (reply['replyToUserName'] as String?)?.trim() ??
                                  '';
                          final createdAt = reply['createdAt'] as Timestamp?;

                          return Padding(
                            padding: EdgeInsets.only(
                              left: depth * 22.0,
                              bottom: 10,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _UserAvatar(
                                  userId: replyUserId,
                                  fallbackUrl: userPhotoUrl,
                                  radius: 14,
                                  iconSize: 14,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                userName,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                            if (createdAt != null)
                                              Text(
                                                _relativeTime(
                                                    createdAt.toDate()),
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.grey.shade600,
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (replyToUserName.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            'Replying to $replyToUserName',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                        ],
                                        const SizedBox(height: 4),
                                        Text(
                                          text,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                        const SizedBox(height: 6),
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: TextButton(
                                            onPressed: () => _startReplyTo(
                                              replyId: replyId,
                                              userId: replyUserId,
                                              userName: userName,
                                            ),
                                            style: TextButton.styleFrom(
                                              minimumSize: const Size(0, 28),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 2,
                                              ),
                                              tapTargetSize: MaterialTapTargetSize
                                                  .shrinkWrap,
                                            ),
                                            child: const Text(
                                              'Reply',
                                              style: TextStyle(fontSize: 12),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }

                        void buildThread(
                          QueryDocumentSnapshot<Map<String, dynamic>> root, {
                          required int depth,
                          required Set<String> visited,
                          required List<Widget> out,
                        }) {
                          if (visited.contains(root.id)) return;
                          visited.add(root.id);

                          out.add(buildReplyTile(root, depth: depth));

                          final kids = childrenByParentId[root.id] ?? const [];
                          for (final child in kids) {
                            buildThread(
                              child,
                              depth: depth + 1,
                              visited: visited,
                              out: out,
                            );
                          }
                        }

                        final widgets = <Widget>[];
                        final visited = <String>{};
                        for (final root in topLevel) {
                          buildThread(
                            root,
                            depth: 0,
                            visited: visited,
                            out: widgets,
                          );
                        }

                        return widgets;
                      })(),
                    ),
                  ),
                if (replyingToName.isNotEmpty)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECE4FF),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE6DAFF)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Replying to $replyingToName',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          onPressed: _clearReplyTo,
                          icon: const Icon(Icons.close, size: 18),
                          splashRadius: 18,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                      ],
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _replyController,
                        focusNode: _replyFocusNode,
                        minLines: 1,
                        maxLines: 3,
                        decoration: InputDecoration(
                          hintText: replyingToName.isNotEmpty
                              ? 'Reply to $replyingToName...'
                              : 'Write a reply...',
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(18),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: _isSending ? null : _submitReply,
                      icon: const Icon(Icons.send),
                      color: const Color(0xFF8C6CFF),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
// ─── Notification Tile ───────────────────────────────────────────────────────

class _NotificationTile extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final AppSession session;

  const _NotificationTile({required this.doc, required this.session});

  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final data = doc.data();
    final type = data['type'] as String? ?? '';
    final fromName = data['fromName'] as String? ?? 'Someone';
    final groupName = data['groupName'] as String? ?? 'a group';
    final read = data['read'] as bool? ?? false;
    final createdAt = data['createdAt'] as Timestamp?;

    final String body;
    final IconData icon;
    if (type == 'member_joined') {
      body = '$fromName joined $groupName';
      icon = Icons.person_add_alt_1_outlined;
    } else if (type == 'new_post') {
      final caption = data['postCaption'] as String? ?? '';
      body = caption.isNotEmpty
          ? '$fromName posted in $groupName: \u201c$caption\u201d'
          : '$fromName posted in $groupName';
      icon = Icons.photo_outlined;
    } else if (type == 'member_left') {
      body = '$fromName left $groupName';
      icon = Icons.person_remove_outlined;
    } else if (type == 'leadership_transfer') {
      body = 'You are now the leader of $groupName';
      icon = Icons.stars_outlined;
    } else {
      body = 'New activity in $groupName';
      icon = Icons.notifications_outlined;
    }

    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () {
        FirebaseFirestore.instance
            .collection('notifications')
            .doc(doc.id)
            .update({'read': true});
        final gId = data['groupId'] as String? ?? '';
        if (gId.isNotEmpty) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => GroupFeedPage(
                groupId: gId,
                groupName: groupName,
                session: session,
              ),
            ),
          );
        }
      },
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: read ? Colors.white.withOpacity(0.6) : const Color(0xFFECE4FF),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE6DAFF)),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFFB388FF).withOpacity(0.25),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: const Color(0xFF8C6CFF), size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(body,
                      style: const TextStyle(fontSize: 14),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  if (createdAt != null)
                    Text(
                      _relativeTime(createdAt.toDate()),
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade600),
                    ),
                ],
              ),
            ),
            if (!read)
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Color(0xFF8C6CFF),
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ─── Recent Post Card ─────────────────────────────────────────────────────────

class _RecentPostCard extends StatelessWidget {
  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final AppSession session;

  const _RecentPostCard({
    required this.doc,
    required this.session,
  });

  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final data = doc.data();
    final userName = data['userName'] as String? ?? 'Someone';
    final groupName = data['groupName'] as String? ?? '';
    final caption = data['caption'] as String? ?? '';
    final imageUrl = data['imageUrl'] as String? ?? '';
    final userPhotoUrl = data['userPhotoUrl'] as String? ?? '';
    final createdAt = data['createdAt'] as Timestamp?;
    final postId = doc.id;
    final postOwnerId = data['userId'] as String? ?? '';
    final likeCount = (data['likeCount'] as int?) ?? 0;
    final likedBy = List<String>.from((data['likedBy'] as List?) ?? []);
    final isLiked = likedBy.contains(session.userId);
    final isOwnPost = postOwnerId == session.userId;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE6DAFF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            child: Row(
              children: [
                _UserAvatar(
                  userId: postOwnerId,
                  fallbackUrl: userPhotoUrl,
                  radius: 18,
                  iconSize: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        userName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      Text(
                        groupName,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (createdAt != null)
                  Text(
                    _relativeTime(createdAt.toDate()),
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade500,
                    ),
                  ),
              ],
            ),
          ),
          if (imageUrl.isNotEmpty)
            ClipRRect(
              borderRadius: const BorderRadius.vertical(bottom: Radius.zero),
              child: Image.network(
                imageUrl,
                width: double.infinity,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          if (caption.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
              child: Text(
                caption,
                style: const TextStyle(fontSize: 14),
              ),
            )
          else
            const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
            child: Row(
              children: [
                IconButton(
                  onPressed: isOwnPost
                      ? null
                      : () => toggleLikeOnPost(
                            postId: postId,
                            currentUserId: session.userId,
                          ),
                  icon: Icon(
                    isLiked ? Icons.favorite : Icons.favorite_border,
                    color: isLiked ? Colors.redAccent : Colors.grey.shade700,
                  ),
                ),
                Text(
                  '$likeCount',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade700,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  likeCount == 1 ? 'like' : 'likes',
                  style: TextStyle(
                    fontSize: 14,
                    color: Colors.grey.shade700,
                  ),
                ),
              ],
            ),
          ),
          PostRepliesSection(
            postId: doc.id,
            session: session,
          ),
        ],
      ),
    );
  }
}

class _UserAvatar extends StatelessWidget {
  final String userId;
  final String fallbackUrl;
  final double radius;
  final double iconSize;

  const _UserAvatar({
    required this.userId,
    required this.fallbackUrl,
    this.radius = 18,
    this.iconSize = 18,
  });

  @override
  Widget build(BuildContext context) {
    if (userId.trim().isEmpty) {
      return _buildAvatar(fallbackUrl);
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .snapshots(),
      builder: (context, snapshot) {
        final profilePicture =
            (snapshot.data?.data()?['profilePicture'] as String?) ?? '';
        final effectiveUrl =
            profilePicture.trim().isNotEmpty ? profilePicture : fallbackUrl;
        return _buildAvatar(effectiveUrl);
      },
    );
  }

  Widget _buildAvatar(String photoUrl) {
    return CircleAvatar(
      radius: radius,
      backgroundColor: const Color(0xFFB388FF),
      child: ClipOval(
        child: photoUrl.isNotEmpty
            ? SizedBox.expand(
                child: Image.network(
                  photoUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Icon(
                    Icons.person,
                    size: iconSize,
                    color: Colors.white,
                  ),
                ),
              )
            : Icon(
                Icons.person,
                size: iconSize,
                color: Colors.white,
              ),
      ),
    );
  }
}

// ─── End Notification Tile ───────────────────────────────────────────────────

class GroupsPage extends StatefulWidget {
  final AppSession session;
  final AppAuth auth;

  const GroupsPage({
    super.key,
    required this.session,
    required this.auth,
  });

  @override
  State<GroupsPage> createState() => _GroupsPageState();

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
                  'createdBy': session.userId,
                  'createdAt': FieldValue.serverTimestamp(),
                  'inviteCode': inviteCode,
                  'bannedUserIds': <String>[],
                });

                await FirebaseFirestore.instance
                    .collection('users')
                    .doc(session.userId)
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
                final groupData = groupDoc.data();
                final bannedUserIdsRaw = groupData['bannedUserIds'];
                final bannedUserIds = bannedUserIdsRaw is Iterable
                    ? bannedUserIdsRaw.map((e) => e.toString()).toSet()
                    : <String>{};

                if (bannedUserIds.contains(session.userId)) {
                  if (context.mounted) {
                    Navigator.pop(context);
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'You have been banned from this group.',
                        ),
                      ),
                    );
                  }
                  return;
                }

                // Fetch current members before joining so we can notify them
                final membersSnap = await FirebaseFirestore.instance
                    .collection('users')
                    .where('groups', arrayContains: groupDoc.id)
                    .get();
                final existingMemberIds =
                    membersSnap.docs.map((d) => d.id).toList();

                await FirebaseFirestore.instance
                    .collection('users')
                    .doc(session.userId)
                    .set({
                  'groups': FieldValue.arrayUnion([groupDoc.id]),
                }, SetOptions(merge: true));

                // Fan out in-app notifications to existing members
                final joinerName = await _resolveDisplayName(session);
                unawaited(
                  NotificationService.instance.writeJoinNotifications(
                    joiningUserId: session.userId,
                    joiningUserName: joinerName,
                    groupId: groupDoc.id,
                    groupName: (groupDoc.data()['name'] as String?)?.trim() ??
                        'a group',
                    existingMemberIds: existingMemberIds,
                  ),
                );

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

  void _openGroup(BuildContext context, String groupId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GroupDetailPage(
          session: session,
          auth: auth,
          groupId: groupId,
        ),
      ),
    );
  }

  void _goToHome(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: HomePage(
          session: session,
          auth: auth,
        ),
        slideFromRight: false,
      ),
    );
  }

  void _goToProfile(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: ProfilePage(
          session: session,
          auth: auth,
        ),
        slideFromRight: true,
      ),
    );
  }
}

class _GroupsPageState extends State<GroupsPage> {
  Set<String> _prevGroupIds = <String>{};
  bool _hasInitializedGroupList = false;
  bool _showingRemovalDialog = false;
  final Set<String> _staleGroupIds = <String>{};
  bool _isReconcilingGroupRefs = false;
  String? _lastGroupRefSignature;

  Future<void> _reconcileDeletedGroupRefs(List<String> groupIds) async {
    if (_isReconcilingGroupRefs || groupIds.isEmpty) return;
    _isReconcilingGroupRefs = true;

    try {
      final existingGroupIds = <String>{};
      for (var i = 0; i < groupIds.length; i += 10) {
        final chunk = groupIds.skip(i).take(10).toList();
        final snap = await FirebaseFirestore.instance
            .collection('groups')
            .where(FieldPath.documentId, whereIn: chunk)
            .get();
        existingGroupIds.addAll(snap.docs.map((d) => d.id));
      }

      final staleGroupIds = groupIds
          .where((id) => id.trim().isNotEmpty && !existingGroupIds.contains(id))
          .toSet();
      if (staleGroupIds.isEmpty) return;

      if (!mounted) return;
      setState(() {
        _staleGroupIds.addAll(staleGroupIds);
      });

      await FirebaseFirestore.instance
          .collection('users')
          .doc(widget.session.userId)
          .set({
        'groups': FieldValue.arrayRemove(staleGroupIds.toList()),
        'mutedGroups': FieldValue.arrayRemove(staleGroupIds.toList()),
      }, SetOptions(merge: true));
    } catch (_) {
      // Best-effort cleanup only. Keep UI responsive even if Firestore write fails.
    } finally {
      _isReconcilingGroupRefs = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final userDoc = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.session.userId);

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
        final currentGroupIds = groups.toSet();
        final signature = [...groups]..sort();
        final groupRefSignature = signature.join('|');
        if (_lastGroupRefSignature != groupRefSignature) {
          _lastGroupRefSignature = groupRefSignature;
          Future<void>(() => _reconcileDeletedGroupRefs(groups));
        }
        final visibleGroups =
            groups.where((id) => !_staleGroupIds.contains(id)).toList();

        if (_hasInitializedGroupList && !_showingRemovalDialog) {
          final removedGroupIds =
              _prevGroupIds.difference(currentGroupIds).toList();
          if (removedGroupIds.isNotEmpty) {
            final recentlyHandledInGroupDetail =
                _lastGroupAccessLossPopupAt != null &&
                    DateTime.now().difference(_lastGroupAccessLossPopupAt!) <
                        const Duration(seconds: 3);
            if (recentlyHandledInGroupDetail) {
              _lastGroupAccessLossPopupAt = null;
            } else {
              _showingRemovalDialog = true;
              final removedGroupId = removedGroupIds.first;

              Future<void>(() async {
                String groupName = 'a group';
                bool wasBanned = false;
                final wasSelfLeave = _lastSelfLeaveAt != null &&
                    _lastSelfLeftGroupId == removedGroupId &&
                    _lastSelfLeaveUserId == widget.session.userId &&
                    DateTime.now().difference(_lastSelfLeaveAt!) <
                        const Duration(seconds: 4);

                if (wasSelfLeave) {
                  _lastSelfLeaveAt = null;
                  _lastSelfLeftGroupId = null;
                  _lastSelfLeaveUserId = null;
                  if (mounted) {
                    setState(() {
                      _showingRemovalDialog = false;
                    });
                  } else {
                    _showingRemovalDialog = false;
                  }
                  return;
                }

                try {
                  final groupSnap = await FirebaseFirestore.instance
                      .collection('groups')
                      .doc(removedGroupId)
                      .get();
                  final groupData = groupSnap.data();
                  final name = (groupData?['name'] as String?)?.trim() ?? '';
                  if (name.isNotEmpty) groupName = name;

                  final bannedUserIdsRaw = groupData?['bannedUserIds'];
                  final bannedUserIds = bannedUserIdsRaw is Iterable
                      ? bannedUserIdsRaw.map((e) => e.toString()).toSet()
                      : <String>{};
                  wasBanned = bannedUserIds.contains(widget.session.userId);
                } catch (_) {}

                if (!mounted) return;

                await showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(
                        wasBanned ? 'You were banned' : 'You were removed'),
                    content: Text(
                      wasBanned
                          ? 'You have been banned from $groupName.'
                          : 'You have been removed from $groupName.',
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Back to Groups'),
                      ),
                    ],
                  ),
                );

                if (mounted) {
                  setState(() {
                    _showingRemovalDialog = false;
                  });
                } else {
                  _showingRemovalDialog = false;
                }
              });
            }
          }
        }

        _prevGroupIds = currentGroupIds;
        _hasInitializedGroupList = true;

        return Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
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
            child: visibleGroups.isEmpty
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
                                  onPressed: () => widget._createGroup(context),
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
                                  onPressed: () => widget._joinGroup(context),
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
                                onPressed: () => widget._createGroup(context),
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
                                onPressed: () => widget._joinGroup(context),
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
                          itemCount: visibleGroups.length,
                          itemBuilder: (context, index) {
                            final groupId = visibleGroups[index];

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
                                  title = (groupData['name'] as String?)
                                              ?.trim()
                                              .isNotEmpty ==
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
                                    onTap: () =>
                                        widget._openGroup(context, groupId),
                                    leading: const Icon(
                                      Icons.group,
                                      color: Color(0xFF8C6CFF),
                                    ),
                                    title: Text(title),
                                    subtitle: Text(subtitle),
                                    trailing: const Icon(
                                      Icons.chevron_right,
                                      color: Color(0xFFB8A8E6),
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
          bottomNavigationBar: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('notifications')
                .where('toUserId', isEqualTo: widget.session.userId)
                .where('read', isEqualTo: false)
                .snapshots(),
            builder: (context, unreadSnap) {
              final unreadCount = unreadSnap.data?.docs.length ?? 0;
              return BottomNavigationBar(
                currentIndex: 1,
                onTap: (index) {
                  if (index == 0) {
                    widget._goToHome(context);
                  } else if (index == 2) {
                    widget._goToProfile(context);
                  }
                },
                selectedItemColor: const Color(0xFF8C6CFF),
                unselectedItemColor: Colors.grey.shade500,
                showUnselectedLabels: true,
                items: [
                  BottomNavigationBarItem(
                    icon: Badge(
                      isLabelVisible: unreadCount > 0,
                      label: Text('$unreadCount'),
                      child: const Icon(Icons.home_outlined),
                    ),
                    activeIcon: Badge(
                      isLabelVisible: unreadCount > 0,
                      label: Text('$unreadCount'),
                      child: const Icon(Icons.home),
                    ),
                    label: 'Home',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.group_outlined),
                    activeIcon: Icon(Icons.group),
                    label: 'Groups',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.person_outline),
                    activeIcon: Icon(Icons.person),
                    label: 'Profile',
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

//individual groups' page class
class GroupDetailPage extends StatefulWidget {
  final AppSession session;
  final AppAuth auth;
  final String groupId;

  const GroupDetailPage({
    super.key,
    required this.session,
    required this.auth,
    required this.groupId,
  });

  @override
  State<GroupDetailPage> createState() => _GroupDetailPageState();

  Future<bool> _confirmAction(
    BuildContext context, {
    required String title,
    required String message,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(confirmLabel),
              ),
            ],
          ),
        ) ??
        false;

    return confirmed;
  }

  Future<void> _leaveGroup(BuildContext context, String groupId) async {
    String groupName = 'the group';
    try {
      final groupSnap = await FirebaseFirestore.instance
          .collection('groups')
          .doc(groupId)
          .get();
      final groupData = groupSnap.data();
      groupName = (groupData?['name'] as String?)?.trim().isNotEmpty == true
          ? groupData!['name'] as String
          : groupName;
      final createdBy = (groupData?['createdBy'] as String?) ?? '';

      if (createdBy.trim().isNotEmpty && createdBy == session.userId) {
        if (context.mounted) {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              content: const Text(
                'You must transfer ownership before leaving the group.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        }
        return;
      }
    } catch (_) {
      // If leadership check fails, continue with normal leave flow.
    }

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
      // Mark intentional self-leave before any realtime updates arrive.
      _lastSelfLeaveAt = DateTime.now();
      _lastSelfLeftGroupId = groupId;
      _lastSelfLeaveUserId = session.userId;
      // Also suppress immediate cross-page access-loss popup.
      _lastGroupAccessLossPopupAt = DateTime.now();

      await FirebaseFirestore.instance
          .collection('users')
          .doc(session.userId)
          .set({
        'groups': FieldValue.arrayRemove([groupId]),
      }, SetOptions(merge: true));

      // Notify remaining members (best-effort)
      unawaited(() async {
        try {
          final leaverName = await _resolveDisplayName(session);
          final remainingSnap = await FirebaseFirestore.instance
              .collection('users')
              .where('groups', arrayContains: groupId)
              .get();
          final remainingIds = remainingSnap.docs.map((d) => d.id).toList();
          await NotificationService.instance.writeMemberLeftNotifications(
            leavingUserId: session.userId,
            leavingUserName: leaverName,
            groupId: groupId,
            groupName: groupName,
            remainingMemberIds: remainingIds,
          );
        } catch (_) {}
      }());

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Left group')),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error: $e')),
        );
      }
    }
  }

  Future<void> _deleteGroup(BuildContext context, String groupId) async {
    try {
      final groupSnap = await FirebaseFirestore.instance
          .collection('groups')
          .doc(groupId)
          .get();
      final groupData = groupSnap.data();
      final createdBy = (groupData?['createdBy'] as String?) ?? '';
      if (createdBy.trim().isEmpty || createdBy != session.userId) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Only the group leader can delete this group.'),
            ),
          );
        }
        return;
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not verify permissions: $e')),
        );
      }
      return;
    }

    final confirmed = await _confirmAction(
      context,
      title: 'Delete group?',
      message: 'Are you sure you want to delete this group?',
      confirmLabel: 'Delete',
    );
    if (!confirmed) return;

    try {
      // Keep client-side deletes within common Firestore rule boundaries:
      // only modify current user's document directly, and delete the group doc.
      await FirebaseFirestore.instance
          .collection('users')
          .doc(session.userId)
          .set({
        'groups': FieldValue.arrayRemove([groupId]),
        'mutedGroups': FieldValue.arrayRemove([groupId]),
      }, SetOptions(merge: true));

      // Best-effort delete of posts in this group. If rules do not allow
      // deleting some or all posts, continue deleting the group itself.
      try {
        final postsInGroup = await FirebaseFirestore.instance
            .collection('posts')
            .where('groupId', isEqualTo: groupId)
            .get();
        for (final postDoc in postsInGroup.docs) {
          try {
            await postDoc.reference.delete();
          } catch (_) {}
        }
      } catch (_) {}

      await FirebaseFirestore.instance.collection('groups').doc(groupId).delete();

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Group deleted')),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error deleting group: $e')),
        );
      }
    }
  }

  Widget buildPage(BuildContext context) {
    final groupDoc =
        FirebaseFirestore.instance.collection('groups').doc(groupId);
    final todayKey = _promptDateKey(DateTime.now());
    final todayPostStream = FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: groupId)
        .where('userId', isEqualTo: session.userId)
        .where('promptDate', isEqualTo: todayKey)
        .limit(1)
        .snapshots();

    final membersStream = FirebaseFirestore.instance
        .collection('users')
        .where('groups', arrayContains: groupId)
        .snapshots();

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: groupDoc.snapshots(),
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
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
            ),
            body: const Center(
              child: Text('Could not load this group.'),
            ),
          );
        }

        final groupData = groupSnapshot.data!.data()!;
        final groupName =
            (groupData['name'] as String?)?.trim().isNotEmpty == true
                ? (groupData['name'] as String).trim()
                : 'Unnamed Group';
        final inviteCode = (groupData['inviteCode'] as String?) ?? 'No code';
        final createdBy = (groupData['createdBy'] as String?) ?? '';
        final isLeader =
            createdBy.trim().isNotEmpty && createdBy == session.userId;
        final bannedUserIdsRaw = groupData['bannedUserIds'];
        final bannedUserIds = bannedUserIdsRaw is Iterable
            ? bannedUserIdsRaw.map((e) => e.toString()).toSet()
            : <String>{};

        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: todayPostStream,
          builder: (context, todayPostSnapshot) {
            final hasPostedToday =
                (todayPostSnapshot.data?.docs.isNotEmpty ?? false);

            return Scaffold(
              backgroundColor: Colors.transparent,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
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
              floatingActionButton: hasPostedToday
                  ? null
                  : FloatingActionButton.extended(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => CreatePostPage(
                              groupId: groupId,
                              groupName: groupName,
                              session: session,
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
                              final combined = [firstName, lastName]
                                  .where((s) => s.isNotEmpty)
                                  .join(' ');

                              if (combined.isNotEmpty) {
                                creatorName = combined;
                              }

                              if (creatorSnapshot.connectionState ==
                                      ConnectionState.waiting &&
                                  createdBy.trim().isNotEmpty) {
                                creatorName = 'Loading...';
                              }

                              return Text(
                                'Owned by: $creatorName',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 14,
                                ),
                              );
                            },
                          ),
                          Builder(builder: (_) {
                            final effective = _effectiveStreak(
                              groupData['groupStreak'] as int?,
                              groupData['lastGroupStreakDate'] as String?,
                            );
                            if (effective == 0) return const SizedBox.shrink();
                            return Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Row(
                                children: [
                                  _streakBadge(effective, dark: false),
                                  const SizedBox(width: 6),
                                  const Text(
                                    'Group streak',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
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
                                      session: session,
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
                          return const Center(
                              child: CircularProgressIndicator());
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
                                    (memberData['profilePicture'] as String?) ??
                                        '';
                                final memberId = memberDoc.id;
                                final isMemberLeader =
                                    createdBy.trim().isNotEmpty &&
                                        memberId == createdBy;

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
                                        child: ClipOval(
                                          child: profilePicture.isNotEmpty
                                              ? SizedBox.expand(
                                                  child: Image.network(
                                                    profilePicture,
                                                    fit: BoxFit.cover,
                                                    errorBuilder: (context,
                                                            error,
                                                            stackTrace) =>
                                                        const Icon(
                                                      Icons.person,
                                                      color: Colors.white,
                                                    ),
                                                  ),
                                                )
                                              : const Icon(
                                                  Icons.person,
                                                  color: Colors.white,
                                                ),
                                        ),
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
                                            if (isMemberLeader) ...[
                                              const SizedBox(height: 2),
                                              Text(
                                                'Leader',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: Colors.grey.shade700,
                                                ),
                                              ),
                                            ],
                                            Builder(builder: (_) {
                                              final effective = _effectiveStreak(
                                                memberData['personalStreak'] as int?,
                                                memberData['lastPersonalPostDate'] as String?,
                                              );
                                              if (effective == 0) return const SizedBox.shrink();
                                              return Padding(
                                                padding: const EdgeInsets.only(top: 2),
                                                child: _streakBadge(effective),
                                              );
                                            }),
                                          ],
                                        ),
                                      ),
                                      if (isLeader &&
                                          memberId != session.userId &&
                                          memberId != createdBy)
                                        PopupMenuButton<String>(
                                          tooltip: 'Member actions',
                                          onSelected: (action) async {
                                            if (action == 'remove') {
                                              final confirmed =
                                                  await _confirmAction(
                                                context,
                                                title: 'Remove member?',
                                                message:
                                                    'This will remove the member from the group. They can re-join later with the invite code.',
                                                confirmLabel: 'Remove',
                                              );
                                              if (!confirmed) return;
                                              await FirebaseFirestore.instance
                                                  .collection('users')
                                                  .doc(memberId)
                                                  .set({
                                                'groups':
                                                    FieldValue.arrayRemove(
                                                        [groupId]),
                                              }, SetOptions(merge: true));
                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                  const SnackBar(
                                                    content:
                                                        Text('Member removed'),
                                                  ),
                                                );
                                              }
                                            }

                                            if (action == 'ban') {
                                              final confirmed =
                                                  await _confirmAction(
                                                context,
                                                title: 'Ban member?',
                                                message:
                                                    'This will remove them from the group and prevent them from joining again until you unban them.',
                                                confirmLabel: 'Ban',
                                              );
                                              if (!confirmed) return;
                                              final batch = FirebaseFirestore
                                                  .instance
                                                  .batch();
                                              final groupRef = FirebaseFirestore
                                                  .instance
                                                  .collection('groups')
                                                  .doc(groupId);
                                              final userRef = FirebaseFirestore
                                                  .instance
                                                  .collection('users')
                                                  .doc(memberId);
                                              batch.set(
                                                groupRef,
                                                {
                                                  'bannedUserIds':
                                                      FieldValue.arrayUnion(
                                                          [memberId]),
                                                },
                                                SetOptions(merge: true),
                                              );
                                              batch.set(
                                                userRef,
                                                {
                                                  'groups':
                                                      FieldValue.arrayRemove(
                                                    [groupId],
                                                  ),
                                                },
                                                SetOptions(merge: true),
                                              );
                                              await batch.commit();
                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                  const SnackBar(
                                                    content:
                                                        Text('Member banned'),
                                                  ),
                                                );
                                              }
                                            }

                                            if (action == 'transfer') {
                                              final confirmed =
                                                  await _confirmAction(
                                                context,
                                                title: 'Transfer ownership?',
                                                message:
                                                    'This will make this member the new group leader. You will lose leader permissions immediately.',
                                                confirmLabel: 'Transfer',
                                              );
                                              if (!confirmed) return;

                                              await FirebaseFirestore.instance
                                                  .collection('groups')
                                                  .doc(groupId)
                                                  .set(
                                                {'createdBy': memberId},
                                                SetOptions(merge: true),
                                              );

                                              // Notify the new leader
                                              unawaited(() async {
                                                try {
                                                  final fromName =
                                                      await _resolveDisplayName(
                                                          session);
                                                  await NotificationService
                                                      .instance
                                                      .writeLeadershipTransferNotification(
                                                    newLeaderUserId: memberId,
                                                    fromUserId: session.userId,
                                                    fromName: fromName,
                                                    groupId: groupId,
                                                    groupName: groupName,
                                                  );
                                                } catch (_) {}
                                              }());

                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context)
                                                    .showSnackBar(
                                                  const SnackBar(
                                                    content: Text(
                                                      'Ownership transferred',
                                                    ),
                                                  ),
                                                );
                                              }
                                            }
                                          },
                                          itemBuilder: (context) => const [
                                            PopupMenuItem(
                                              value: 'remove',
                                              child: Text('Remove from group'),
                                            ),
                                            PopupMenuItem(
                                              value: 'ban',
                                              child: Text('Ban from group'),
                                            ),
                                            PopupMenuItem(
                                              value: 'transfer',
                                              child: Text('Transfer ownership'),
                                            ),
                                          ],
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
                    if (isLeader && bannedUserIds.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'Banned',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1D123D),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: bannedUserIds.map((bannedUserId) {
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: FutureBuilder<
                                  DocumentSnapshot<Map<String, dynamic>>>(
                                future: FirebaseFirestore.instance
                                    .collection('users')
                                    .doc(bannedUserId)
                                    .get(),
                                builder: (context, bannedSnapshot) {
                                  final data = bannedSnapshot.data?.data();
                                  final firstName =
                                      (data?['firstName'] as String?)?.trim() ??
                                          '';
                                  final lastName =
                                      (data?['lastName'] as String?)?.trim() ??
                                          '';
                                  final combined = [firstName, lastName]
                                      .where((s) => s.isNotEmpty)
                                      .join(' ')
                                      .trim();
                                  final label = combined.isNotEmpty
                                      ? combined
                                      : (data?['email'] as String?)
                                                  ?.trim()
                                                  .isNotEmpty ==
                                              true
                                          ? (data?['email'] as String).trim()
                                          : bannedUserId;

                                  return Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          label,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: () async {
                                          await FirebaseFirestore.instance
                                              .collection('groups')
                                              .doc(groupId)
                                              .set({
                                            'bannedUserIds':
                                                FieldValue.arrayRemove(
                                                    [bannedUserId]),
                                          }, SetOptions(merge: true));
                                          if (context.mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              const SnackBar(
                                                content:
                                                    Text('Member unbanned'),
                                              ),
                                            );
                                          }
                                        },
                                        child: const Text('Unban'),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                      stream: FirebaseFirestore.instance
                          .collection('users')
                          .doc(session.userId)
                          .snapshots(),
                      builder: (context, userSnap) {
                        final mutedRaw =
                            userSnap.data?.data()?['mutedGroups'];
                        final isMuted = (mutedRaw is List)
                            ? mutedRaw.contains(groupId)
                            : false;
                        return SizedBox(
                          width: double.infinity,
                          height: 52,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final userRef = FirebaseFirestore.instance
                                  .collection('users')
                                  .doc(session.userId);
                              if (isMuted) {
                                await userRef.set(
                                  {
                                    'mutedGroups':
                                        FieldValue.arrayRemove([groupId])
                                  },
                                  SetOptions(merge: true),
                                );
                              } else {
                                await userRef.set(
                                  {
                                    'mutedGroups':
                                        FieldValue.arrayUnion([groupId])
                                  },
                                  SetOptions(merge: true),
                                );
                              }
                            },
                            icon: Icon(
                              isMuted
                                  ? Icons.notifications_off_outlined
                                  : Icons.notifications_outlined,
                            ),
                            label: Text(
                              isMuted
                                  ? 'Unmute notifications'
                                  : 'Mute notifications',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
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
                        );
                      },
                    ),
                    const SizedBox(height: 12),
                    if (isLeader)
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 52,
                              child: OutlinedButton.icon(
                                onPressed: () => _leaveGroup(context, groupId),
                                icon: const Icon(Icons.logout),
                                label: const Text(
                                  'Leave group',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFE57373),
                                  side: const BorderSide(
                                    color: Color(0xFFE57373),
                                    width: 1.4,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(26),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: SizedBox(
                              height: 52,
                              child: OutlinedButton.icon(
                                onPressed: () => _deleteGroup(context, groupId),
                                icon: const Icon(Icons.delete_outline),
                                label: const Text(
                                  'Delete group',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFE57373),
                                  side: const BorderSide(
                                    color: Color(0xFFE57373),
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
                      )
                    else
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: OutlinedButton.icon(
                          onPressed: () => _leaveGroup(context, groupId),
                          icon: const Icon(Icons.logout),
                          label: const Text(
                            'Leave group',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFE57373),
                            side: const BorderSide(
                              color: Color(0xFFE57373),
                              width: 1.4,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(26),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _promptDateKey(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}

class _GroupDetailPageState extends State<GroupDetailPage> {
  bool _handledAccessLoss = false;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _groupSub;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _userSub;
  Timer? _midnightRefreshTimer;

  @override
  void initState() {
    super.initState();
    _scheduleMidnightRefresh();

    final groupDoc =
        FirebaseFirestore.instance.collection('groups').doc(widget.groupId);
    final userDoc = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.session.userId);

    _groupSub = groupDoc.snapshots().listen((snap) async {
      if (_handledAccessLoss || !mounted) return;
      final data = snap.data();
      final bannedUserIdsRaw = data?['bannedUserIds'];
      final bannedUserIds = bannedUserIdsRaw is Iterable
          ? bannedUserIdsRaw.map((e) => e.toString()).toSet()
          : <String>{};

      if (bannedUserIds.contains(widget.session.userId)) {
        _handledAccessLoss = true;
        await _showAccessLostDialog(
          title: 'You were banned',
          message: 'You have been banned from this group.',
        );
      }
    });

    _userSub = userDoc.snapshots().listen((snap) async {
      if (_handledAccessLoss || !mounted) return;
      final data = snap.data();
      final groups = List<String>.from((data?['groups'] as List?) ?? []);
      if (!groups.contains(widget.groupId)) {
        final wasSelfLeave = _lastSelfLeaveAt != null &&
            _lastSelfLeftGroupId == widget.groupId &&
            _lastSelfLeaveUserId == widget.session.userId &&
            DateTime.now().difference(_lastSelfLeaveAt!) <
                const Duration(seconds: 4);
        if (wasSelfLeave) {
          _lastSelfLeaveAt = null;
          _lastSelfLeftGroupId = null;
          _lastSelfLeaveUserId = null;
          return;
        }
        _handledAccessLoss = true;
        await _showAccessLostDialog(
          title: 'You were removed',
          message: 'You have been removed from this group.',
        );
      }
    });
  }

  void _scheduleMidnightRefresh() {
    _midnightRefreshTimer?.cancel();
    final now = DateTime.now();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    final wait = nextMidnight.difference(now);

    _midnightRefreshTimer = Timer(wait, () {
      if (!mounted) return;
      setState(() {});
      _scheduleMidnightRefresh();
    });
  }

  Future<void> _showAccessLostDialog({
    required String title,
    required String message,
  }) async {
    if (!mounted) return;
    _lastGroupAccessLossPopupAt = DateTime.now();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Back to Groups'),
          ),
        ],
      ),
    );

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _groupSub?.cancel();
    _userSub?.cancel();
    _midnightRefreshTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.buildPage(context);
  }
}

class GroupFeedPage extends StatefulWidget {
  final String groupId;
  final String groupName;
  final AppSession session;

  const GroupFeedPage({
    super.key,
    required this.groupId,
    required this.groupName,
    required this.session,
  });

  @override
  State<GroupFeedPage> createState() => _GroupFeedPageState();
}

class _GroupFeedPageState extends State<GroupFeedPage> {
  final ScrollController _scrollController = ScrollController();
  DateTime? _jumpToDate;
  String? _jumpDateKey;

  static const int _jumpPageSize = 40;
  bool _jumpLoadingInitial = false;
  bool _jumpLoadingNewer = false;
  bool _jumpLoadingOlder = false;
  bool _jumpHasMoreNewer = true;
  bool _jumpHasMoreOlder = true;
  Object? _jumpError;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _jumpDocs = [];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

  DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

  DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

  String _formatShortDate(DateTime d) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[d.month]} ${d.day}, ${d.year}';
  }

  Future<void> _pickJumpDate() async {
    final now = DateTime.now();
    final initial = _jumpToDate ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(now.year, now.month, now.day),
      helpText: 'Jump to date',
    );
    if (picked == null) return;
    if (!mounted) return;
    setState(() {
      _jumpToDate = picked;
      _jumpDateKey = _dayKey(picked);
    });
    await _loadJumpInitial();
    if (!mounted) return;
    // Start slightly below the top so desktop scroll-up can reveal "newer" loads.
    final target = _scrollController.hasClients ? 120.0 : 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(target.clamp(0.0, max));
    });
  }

  void _clearJumpDate() {
    setState(() {
      _jumpToDate = null;
      _jumpDateKey = null;
      _jumpDocs.clear();
      _jumpError = null;
    });
    _scrollController.jumpTo(0);
  }

  Timestamp? _createdAtOf(QueryDocumentSnapshot<Map<String, dynamic>> d) {
    final ts = d.data()['createdAt'];
    return ts is Timestamp ? ts : null;
  }

  Future<void> _loadJumpInitial() async {
    final date = _jumpToDate;
    if (date == null) return;
    if (_jumpLoadingInitial) return;

    setState(() {
      _jumpLoadingInitial = true;
      _jumpError = null;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('groupId', isEqualTo: widget.groupId);

      // Start at the selected day by anchoring at end-of-day (so that day is included),
      // but fetch a page of posts around that anchor (newest-first).
      final snap = await baseQuery
          .where(
            'createdAt',
            isLessThanOrEqualTo: Timestamp.fromDate(_endOfDay(date)),
          )
          .orderBy('createdAt', descending: true)
          .limit(_jumpPageSize)
          .get();

      final docs = snap.docs;
      setState(() {
        _jumpDocs
          ..clear()
          ..addAll(docs);
        _jumpHasMoreOlder = docs.length == _jumpPageSize;
        _jumpHasMoreNewer = true; // there may be newer posts above the anchor
      });
    } catch (e) {
      setState(() {
        _jumpError = e;
      });
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingInitial = false;
        });
      }
    }
  }

  Future<void> _loadMoreOlder() async {
    if (_jumpLoadingOlder || !_jumpHasMoreOlder) return;
    if (_jumpDocs.isEmpty) return;

    final oldestTs = _createdAtOf(_jumpDocs.last);
    if (oldestTs == null) return;

    setState(() {
      _jumpLoadingOlder = true;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('groupId', isEqualTo: widget.groupId);

      final snap = await baseQuery
          .where('createdAt', isLessThan: oldestTs)
          .orderBy('createdAt', descending: true)
          .limit(_jumpPageSize)
          .get();

      final docs = snap.docs;
      setState(() {
        _jumpDocs.addAll(docs);
        _jumpHasMoreOlder = docs.length == _jumpPageSize;
      });
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingOlder = false;
        });
      }
    }
  }

  Future<void> _loadMoreNewer() async {
    if (_jumpLoadingNewer || !_jumpHasMoreNewer) return;
    if (_jumpDocs.isEmpty) return;

    final newestTs = _createdAtOf(_jumpDocs.first);
    if (newestTs == null) return;

    setState(() {
      _jumpLoadingNewer = true;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('groupId', isEqualTo: widget.groupId);

      final snap = await baseQuery
          .where('createdAt', isGreaterThan: newestTs)
          .orderBy('createdAt', descending: false)
          .limit(_jumpPageSize)
          .get();

      final docsAsc = snap.docs;
      final docsDesc = docsAsc.reversed.toList();

      final hadClients = _scrollController.hasClients;
      final beforeOffset = hadClients ? _scrollController.offset : 0.0;
      final nearTop = hadClients && beforeOffset <= 140;

      setState(() {
        _jumpDocs.insertAll(0, docsDesc);
        _jumpHasMoreNewer = docsAsc.length == _jumpPageSize;
      });

      // On desktop, if you're already at the very top, prepend won't create any
      // "scrollable" space above. Nudge the offset down a bit to preserve the
      // feeling that you can continue scrolling up for more.
      if (nearTop) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final max = _scrollController.position.maxScrollExtent;
          _scrollController.jumpTo((beforeOffset + 260).clamp(0.0, max));
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingNewer = false;
        });
      }
    }
  }

  void _onScroll() {
    if (_jumpToDate == null) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;

    // Near top => load newer
    if (pos.pixels <= 220) {
      unawaited(_loadMoreNewer());
    }
    // Near bottom => load older
    if (pos.pixels >= pos.maxScrollExtent - 260) {
      unawaited(_loadMoreOlder());
    }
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

  @override
  Widget build(BuildContext context) {
    final groupStream = FirebaseFirestore.instance
        .collection('groups')
        .doc(widget.groupId)
        .snapshots();
    final baseQuery = FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: widget.groupId);
    final feedQuery = baseQuery.orderBy('createdAt', descending: true);
    final feedStream = feedQuery.snapshots();

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          '${widget.groupName} Feed',
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: Color(0xFF1D123D),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Jump to date',
            onPressed: _pickJumpDate,
            icon: const Icon(Icons.calendar_month_outlined),
          ),
        ],
      ),
      body: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: groupStream,
        builder: (context, groupSnapshot) {
          final groupData = groupSnapshot.data?.data();
          final createdBy = (groupData?['createdBy'] as String?) ?? '';
          final isLeader =
              createdBy.trim().isNotEmpty && createdBy == widget.session.userId;

          return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: feedStream,
            builder: (context, snapshot) {
              // If we're in "jump" mode, we render from a paged list that can load
              // both newer and older posts around the selected date.
              if (_jumpToDate != null) {
                final jumpBannerDate = _jumpToDate!;

                if (_jumpDateKey != _dayKey(jumpBannerDate) &&
                    !_jumpLoadingInitial) {
                  // Safety: if state somehow desynced, reload.
                  unawaited(_loadJumpInitial());
                }

                if (_jumpLoadingInitial && _jumpDocs.isEmpty) {
                  return const Center(child: CircularProgressIndicator());
                }

                if (_jumpError != null && _jumpDocs.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Could not load the group feed for that date.\n$_jumpError',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }

                final docs = _jumpDocs;

                if (docs.isEmpty) {
                  return Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFECE4FF),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0xFFE6DAFF)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Showing from ${_formatShortDate(jumpBannerDate)}',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFF1D123D),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              TextButton(
                                onPressed: _clearJumpDate,
                                child: const Text('Clear'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'No posts found on or before ${_formatShortDate(jumpBannerDate)}.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                }

                // Group by day (same as the stream version)
                final orderedDocs = docs.toList();
                final groupedPosts =
                    <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
                final orderedDays = <String>[];

                for (final doc in orderedDocs) {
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

                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFECE4FF),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0xFFE6DAFF)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'Showing from ${_formatShortDate(jumpBannerDate)}',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1D123D),
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (_jumpLoadingNewer || _jumpLoadingOlder)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                ),
                              ),
                            TextButton(
                              onPressed: _clearJumpDate,
                              child: const Text('Clear'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                        itemCount: orderedDays.length,
                        itemBuilder: (context, index) {
                          final dayKey = orderedDays[index];
                          final dayPosts = groupedPosts[dayKey]!;
                          final firstTimestamp =
                              dayPosts.first.data()['createdAt'] as Timestamp;
                          final dayDate = firstTimestamp.toDate();

                          final dayPrompt =
                              dayPosts.first.data()['prompt'] as String? ?? '';

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SizedBox(height: 20),
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 14),
                                decoration: BoxDecoration(
                                  gradient: const LinearGradient(
                                    colors: [
                                      Color(0xFFB57CFF),
                                      Color(0xFF8C6CFF)
                                    ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _formatDayHeader(dayDate),
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white70,
                                        letterSpacing: 0.5,
                                      ),
                                    ),
                                    if (dayPrompt.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        dayPrompt,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              ...dayPosts.map((postDoc) {
                                final post = postDoc.data();
                                final postId = postDoc.id;
                                final postUserId =
                                    (post['userId'] as String?) ?? '';
                                final userName =
                                    (post['userName'] as String?) ?? 'Unknown user';
                                final userPhotoUrl =
                                    (post['userPhotoUrl'] as String?) ?? '';
                                final caption = (post['caption'] as String?) ?? '';
                                final imageUrl = (post['imageUrl'] as String?) ?? '';
                                final timestamp =
                                    post['createdAt'] as Timestamp?;
                                final postedAt = timestamp?.toDate();
                                final isOwn =
                                    postUserId == widget.session.userId;
                                final postOwnerId =
                                    post['userId'] as String? ?? '';
                                final likeCount = (post['likeCount'] as int?) ?? 0;
                                final likedBy = List<String>.from(
                                    (post['likedBy'] as List?) ?? []);
                                final isLiked =
                                    likedBy.contains(widget.session.userId);
                                final isOwnPost =
                                    postOwnerId == widget.session.userId;
                                final canDeletePost = isOwn || isLeader;

                                return Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.only(bottom: 12),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(24),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding:
                                            const EdgeInsets.fromLTRB(16, 14, 8, 10),
                                        child: Row(
                                          children: [
                                            _UserAvatar(
                                              userId: postUserId,
                                              fallbackUrl: userPhotoUrl,
                                              radius: 18,
                                              iconSize: 18,
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    userName,
                                                    style: const TextStyle(
                                                      fontSize: 15,
                                                      fontWeight: FontWeight.w700,
                                                    ),
                                                  ),
                                                  if (postedAt != null)
                                                    Text(
                                                      _formatTime(postedAt),
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        color: Colors.grey.shade600,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            if (canDeletePost)
                                              IconButton(
                                                icon: const Icon(
                                                    Icons.delete_outline, size: 20),
                                                color: Colors.grey.shade500,
                                                tooltip: 'Delete post',
                                                onPressed: () async {
                                                  await FirebaseFirestore.instance
                                                      .collection('posts')
                                                      .doc(postId)
                                                      .delete();
                                                },
                                              ),
                                          ],
                                        ),
                                      ),
                                      if (imageUrl.isNotEmpty)
                                        ClipRRect(
                                          borderRadius: const BorderRadius.vertical(
                                              bottom: Radius.zero),
                                          child: Image.network(
                                            imageUrl,
                                            width: double.infinity,
                                            fit: BoxFit.cover,
                                            errorBuilder:
                                                (context, error, stackTrace) {
                                              return Container(
                                                height: 180,
                                                color: const Color(0xFFF1EBFF),
                                                alignment: Alignment.center,
                                                child: const Text(
                                                    'Could not load image'),
                                              );
                                            },
                                          ),
                                        ),
                                      if (caption.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              16, 10, 16, 14),
                                          child: Text(
                                            caption,
                                            style: const TextStyle(fontSize: 14),
                                          ),
                                        )
                                      else
                                        const SizedBox(height: 8),
                                      Padding(
                                        padding:
                                            const EdgeInsets.fromLTRB(8, 0, 8, 10),
                                        child: Row(
                                          children: [
                                            IconButton(
                                              onPressed: isOwnPost
                                                  ? null
                                                  : () => toggleLikeOnPost(
                                                        postId: postId,
                                                        currentUserId: widget
                                                            .session.userId,
                                                      ),
                                              icon: Icon(
                                                isLiked
                                                    ? Icons.favorite
                                                    : Icons.favorite_border,
                                                color: isLiked
                                                    ? Colors.redAccent
                                                    : Colors.grey.shade700,
                                              ),
                                            ),
                                            Text(
                                              '$likeCount',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.grey.shade700,
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              likeCount == 1 ? 'like' : 'likes',
                                              style: TextStyle(
                                                fontSize: 14,
                                                color: Colors.grey.shade700,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      PostRepliesSection(
                                        postId: postId,
                                        session: widget.session,
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                );
              }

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

              // Firestore index uses DESC; reverse here so oldest→newest
              // final orderedDocs = docs.reversed.toList();
              final orderedDocs = docs.toList();

              final groupedPosts =
                  <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
              final orderedDays = <String>[];

              for (final doc in orderedDocs) {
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

              final effective = _effectiveStreak(
                groupData?['groupStreak'] as int?,
                groupData?['lastGroupStreakDate'] as String?,
              );

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 16, bottom: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.bolt, size: 20, color: Color(0xFFFFB300)),
                        const SizedBox(width: 4),
                        Text(
                          effective > 0 ? '$effective day streak' : 'No active streak',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: effective > 0
                                ? const Color(0xFFFFB300)
                                : Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      itemCount: orderedDays.length,
                      itemBuilder: (context, index) {
                        final dayKey = orderedDays[index];
                        final dayPosts = groupedPosts[dayKey]!;
                        final firstTimestamp =
                            dayPosts.first.data()['createdAt'] as Timestamp;
                        final dayDate = firstTimestamp.toDate();
                        final dayPrompt =
                            dayPosts.first.data()['prompt'] as String? ?? '';

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 20),
                            // day header
                            Container(
                              width: double.infinity,
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 14),
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [Color(0xFFB57CFF), Color(0xFF8C6CFF)],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _formatDayHeader(dayDate),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white70,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                  if (dayPrompt.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      dayPrompt,
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            // individual post rendering
                            ...dayPosts.map((postDoc) {
                              final post = postDoc.data();
                              final postId = postDoc.id;
                              final postUserId = (post['userId'] as String?) ?? '';
                              final userName =
                                  (post['userName'] as String?) ?? 'Unknown user';
                              final userPhotoUrl =
                                  (post['userPhotoUrl'] as String?) ?? '';
                              final caption = (post['caption'] as String?) ?? '';
                              final imageUrl = (post['imageUrl'] as String?) ?? '';
                              final timestamp = post['createdAt'] as Timestamp?;
                              final postedAt = timestamp?.toDate();
                              final isOwn = postUserId == widget.session.userId;
                              final postOwnerId = post['userId'] as String? ?? '';
                              final likeCount = (post['likeCount'] as int?) ?? 0;
                              final likedBy =
                                  List<String>.from((post['likedBy'] as List?) ?? []);
                              final isLiked = likedBy.contains(widget.session.userId);
                              final isOwnPost = postOwnerId == widget.session.userId;
                              final canDeletePost = isOwn || isLeader;

                              return Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 12),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(24),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
                                      child: Row(
                                        children: [
                                          _UserAvatar(
                                            userId: postUserId,
                                            fallbackUrl: userPhotoUrl,
                                            radius: 18,
                                            iconSize: 18,
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  userName,
                                                  style: const TextStyle(
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                                if (postedAt != null)
                                                  Text(
                                                    _formatTime(postedAt),
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: Colors.grey.shade600,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          if (canDeletePost)
                                            IconButton(
                                              icon: const Icon(Icons.delete_outline, size: 20),
                                              color: Colors.grey.shade500,
                                              tooltip: 'Delete post',
                                              onPressed: () async {
                                                final confirmed = await showDialog<bool>(
                                                  context: context,
                                                  builder: (ctx) => AlertDialog(
                                                    title: const Text('Delete post?'),
                                                    content: Text(
                                                      isOwn
                                                          ? 'This will permanently remove your post.'
                                                          : 'This will permanently remove this post.',
                                                    ),
                                                    actions: [
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(ctx, false),
                                                        child: const Text('Cancel'),
                                                      ),
                                                      TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(ctx, true),
                                                        child: const Text(
                                                          'Delete',
                                                          style: TextStyle(color: Colors.red),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                if (confirmed == true) {
                                                  await FirebaseFirestore.instance
                                                      .collection('posts')
                                                      .doc(postId)
                                                      .delete();
                                                }
                                              },
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (imageUrl.isNotEmpty)
                                      ClipRRect(
                                        borderRadius:
                                            const BorderRadius.vertical(bottom: Radius.zero),
                                        child: Image.network(
                                          imageUrl,
                                          width: double.infinity,
                                          fit: BoxFit.cover,
                                          errorBuilder: (context, error, stackTrace) {
                                            return Container(
                                              height: 180,
                                              color: const Color(0xFFF1EBFF),
                                              alignment: Alignment.center,
                                              child: const Text('Could not load image'),
                                            );
                                          },
                                        ),
                                      ),
                                    if (caption.isNotEmpty)
                                      Padding(
                                        padding:
                                            const EdgeInsets.fromLTRB(16, 10, 16, 14),
                                        child: Text(
                                          caption,
                                          style: const TextStyle(fontSize: 14),
                                        ),
                                      )
                                    else
                                      const SizedBox(height: 8),
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                                      child: Row(
                                        children: [
                                          IconButton(
                                            onPressed: isOwnPost
                                                ? null
                                                : () => toggleLikeOnPost(
                                                      postId: postId,
                                                      currentUserId: widget.session.userId,
                                                    ),
                                            icon: Icon(
                                              isLiked ? Icons.favorite : Icons.favorite_border,
                                              color: isLiked
                                                  ? Colors.redAccent
                                                  : Colors.grey.shade700,
                                            ),
                                          ),
                                          Text(
                                            '$likeCount',
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            likeCount == 1 ? 'like' : 'likes',
                                            style: TextStyle(
                                              fontSize: 14,
                                              color: Colors.grey.shade700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    PostRepliesSection(
                                      postId: postId,
                                      session: widget.session,
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

// ─── Streak helpers (top-level) ───────────────────────────────────────────

DateTime _parseDateKey(String key) {
  final parts = key.split('-');
  return DateTime(int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
}

String _dateKey(DateTime date) {
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '${date.year}-$m-$d';
}

bool _isConsecutiveDay(String earlier, String later) {
  final a = _parseDateKey(earlier);
  final b = _parseDateKey(later);
  final diff = DateTime(b.year, b.month, b.day)
      .difference(DateTime(a.year, a.month, a.day))
      .inDays;
  return diff == 1;
}

/// Returns the effective streak to display, accounting for lazy reset.
/// Returns 0 if lastDate is more than 1 day ago (streak broken).
int _effectiveStreak(int? storedStreak, String? lastDate) {
  if (storedStreak == null || lastDate == null) return 0;
  final today = _dateKey(DateTime.now());
  if (lastDate == today) return storedStreak;
  if (_isConsecutiveDay(lastDate, today)) return storedStreak; // yesterday — still alive
  return 0;
}

/// Updates the user's personal streak after a successful post.
Future<void> _updatePersonalStreak(String userId) async {
  final today = _dateKey(DateTime.now());
  final ref = FirebaseFirestore.instance.collection('users').doc(userId);
  final snap = await ref.get();
  final data = snap.data() ?? {};

  final lastDate = data['lastPersonalPostDate'] as String?;
  final currentStreak = (data['personalStreak'] as int?) ?? 0;

  if (lastDate == today) return; // already counted today

  final int newStreak;
  if (lastDate != null && _isConsecutiveDay(lastDate, today)) {
    newStreak = currentStreak + 1;
  } else {
    newStreak = 1; // first post or gap
  }

  await ref.set({
    'personalStreak': newStreak,
    'lastPersonalPostDate': today,
  }, SetOptions(merge: true));
}

/// Updates the group streak if every member has posted today.
Future<void> _updateGroupStreak(String groupId) async {
  final today = _dateKey(DateTime.now());

  final membersSnap = await FirebaseFirestore.instance
      .collection('users')
      .where('groups', arrayContains: groupId)
      .get();

  if (membersSnap.docs.isEmpty) return;

  for (final memberDoc in membersSnap.docs) {
    final postSnap = await FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: groupId)
        .where('userId', isEqualTo: memberDoc.id)
        .where('promptDate', isEqualTo: today)
        .limit(1)
        .get();
    if (postSnap.docs.isEmpty) return; // not everyone has posted yet
  }

  // All members posted today — update group streak
  final groupRef = FirebaseFirestore.instance.collection('groups').doc(groupId);
  final groupSnap = await groupRef.get();
  final gData = groupSnap.data() ?? {};

  final lastDate = gData['lastGroupStreakDate'] as String?;
  final currentStreak = (gData['groupStreak'] as int?) ?? 0;

  if (lastDate == today) return; // already updated today

  final int newStreak;
  if (lastDate != null && _isConsecutiveDay(lastDate, today)) {
    newStreak = currentStreak + 1;
  } else {
    newStreak = 1;
  }

  await groupRef.set({
    'groupStreak': newStreak,
    'lastGroupStreakDate': today,
  }, SetOptions(merge: true));
}

/// Minimal energetic streak badge. Returns SizedBox.shrink() when count is 0.
Widget _streakBadge(int count, {bool dark = true}) {
  if (count == 0) return const SizedBox.shrink();
  final textColor = dark ? const Color(0xFF1D123D) : Colors.white;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.bolt, size: 16, color: Color(0xFFFFB300)),
      const SizedBox(width: 2),
      Text(
        '$count',
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: textColor,
        ),
      ),
    ],
  );
}

// ──────────────────────────────────────────────────────────────────────────

class CreatePostPage extends StatefulWidget {
  final String groupId;
  final String groupName;
  final AppSession session;

  const CreatePostPage({
    super.key,
    required this.groupId,
    required this.groupName,
    required this.session,
  });

  @override
  State<CreatePostPage> createState() => _CreatePostPageState();
}

class _CreatePostPageState extends State<CreatePostPage> {
  final TextEditingController _captionController = TextEditingController();
  final ImagePicker _imagePicker = ImagePicker();

  XFile? _selectedImage;
  Uint8List? _selectedImageBytes;
  bool _isPosting = false;
  String? _todayPrompt;
  bool _promptLoading = true;

  @override
  void initState() {
    super.initState();
    _loadTodayPrompt();
  }

  @override
  void dispose() {
    _captionController.dispose();
    super.dispose();
  }

  Future<void> _loadTodayPrompt() async {
    final now = DateTime.now();
    final key = _promptDateKey(now);
    setState(() {
      _promptLoading = true;
    });
    final prompt = await fetchDailyGeminiPrompt(key);
    if (!mounted) return;
    setState(() {
      _todayPrompt = prompt;
      _promptLoading = false;
    });
  }

  String _promptDateKey(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  String _effectivePromptForPost() {
    final now = DateTime.now();
    final key = _promptDateKey(now);
    return _todayPrompt ?? fallbackDailyPrompt(key);
  }

  Future<void> _pickImage(ImageSource source) async {
    final picked = await _imagePicker.pickImage(
      source: source,
      imageQuality: 85,
    );

    if (picked == null) return;

    final bytes = await picked.readAsBytes();
    setState(() {
      _selectedImage = picked;
      _selectedImageBytes = bytes;
    });
  }

  Future<String> _uploadImage(XFile file) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final key =
        'posts/${widget.groupId}/${widget.session.userId}_$timestamp.jpg';
    final bytes = _selectedImageBytes ?? await file.readAsBytes();
    return S3StorageService.uploadBytes(
      bytes: bytes,
      key: key,
      contentType: 'image/jpeg',
    );
  }

  Future<void> _submitPost() async {
    final caption = _captionController.text.trim();

    if (caption.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add a caption.')),
      );
      return;
    }

    final promptDate = _promptDateKey(DateTime.now());
    final existingPostToday = await FirebaseFirestore.instance
        .collection('posts')
        .where('groupId', isEqualTo: widget.groupId)
        .where('userId', isEqualTo: widget.session.userId)
        .where('promptDate', isEqualTo: promptDate)
        .limit(1)
        .get();

    if (existingPostToday.docs.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You already posted today.')),
      );
      return;
    }

    setState(() {
      _isPosting = true;
    });

    try {
      final promptText = _effectivePromptForPost();

      final imageUrl =
          _selectedImage != null ? await _uploadImage(_selectedImage!) : '';

      final posterName = await _resolveDisplayName(widget.session);

      final postRef = await FirebaseFirestore.instance.collection('posts').add({
        'groupId': widget.groupId,
        'groupName': widget.groupName,
        'userId': widget.session.userId,
        'userName': posterName,
        'userEmail': widget.session.email,
        'userPhotoUrl': widget.session.photoUrl ?? '',
        'caption': caption,
        'imageUrl': imageUrl,
        'prompt': promptText,
        'promptDate': promptDate,
        'likeCount': 0,
        'likedBy': <String>[],
        'createdAt': FieldValue.serverTimestamp(),
      });

      // Update personal and group streaks (best-effort, never blocks the post)
      unawaited(() async {
        try {
          await _updatePersonalStreak(widget.session.userId);
          await _updateGroupStreak(widget.groupId);
        } catch (_) {}
      }());

      // Fan out in-app notifications to group members (best-effort)
      unawaited(() async {
        try {
          final membersSnap = await FirebaseFirestore.instance
              .collection('users')
              .where('groups', arrayContains: widget.groupId)
              .get();
          final memberIds = membersSnap.docs.map((d) => d.id).toList();
          await NotificationService.instance.writePostNotifications(
            postingUserId: widget.session.userId,
            postingUserName: posterName,
            groupId: widget.groupId,
            groupName: widget.groupName,
            postId: postRef.id,
            caption: caption,
            memberIds: memberIds,
          );
        } catch (_) {
          // Notification fan-out failure must never block the post flow
        }
      }());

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
    final displayPrompt =
        _todayPrompt ?? fallbackDailyPrompt(_promptDateKey(DateTime.now()));

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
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
                  _promptLoading && _todayPrompt == null
                      ? const SizedBox(
                          height: 24,
                          width: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          displayPrompt,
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
                      child: Image.memory(
                        _selectedImageBytes!,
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

class PersonalFeedPage extends StatefulWidget {
  final AppSession session;

  const PersonalFeedPage({
    super.key,
    required this.session,
  });

  @override
  State<PersonalFeedPage> createState() => _PersonalFeedPageState();
}

class _PersonalFeedPageState extends State<PersonalFeedPage> {
  final ScrollController _scrollController = ScrollController();
  DateTime? _jumpToDate;
  String? _jumpDateKey;

  static const int _jumpPageSize = 40;
  bool _jumpLoadingInitial = false;
  bool _jumpLoadingNewer = false;
  bool _jumpLoadingOlder = false;
  bool _jumpHasMoreNewer = true;
  bool _jumpHasMoreOlder = true;
  Object? _jumpError;
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _jumpDocs = [];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  String _dayKey(DateTime d) => '${d.year}-${d.month}-${d.day}';

  DateTime _endOfDay(DateTime d) =>
      DateTime(d.year, d.month, d.day, 23, 59, 59, 999);

  String _formatShortDate(DateTime d) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[d.month]} ${d.day}, ${d.year}';
  }

  Future<void> _pickJumpDate() async {
    final now = DateTime.now();
    final initial = _jumpToDate ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(2020, 1, 1),
      lastDate: DateTime(now.year, now.month, now.day),
      helpText: 'Jump to date',
    );
    if (picked == null) return;
    if (!mounted) return;
    setState(() {
      _jumpToDate = picked;
      _jumpDateKey = _dayKey(picked);
    });
    await _loadJumpInitial();
    if (!mounted) return;
    final target = _scrollController.hasClients ? 120.0 : 0.0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final max = _scrollController.position.maxScrollExtent;
      _scrollController.jumpTo(target.clamp(0.0, max));
    });
  }

  void _clearJumpDate() {
    setState(() {
      _jumpToDate = null;
      _jumpDateKey = null;
      _jumpDocs.clear();
      _jumpError = null;
    });
    _scrollController.jumpTo(0);
  }

  Timestamp? _createdAtOf(QueryDocumentSnapshot<Map<String, dynamic>> d) {
    final ts = d.data()['createdAt'];
    return ts is Timestamp ? ts : null;
  }

  Future<void> _loadJumpInitial() async {
    final date = _jumpToDate;
    if (date == null) return;
    if (_jumpLoadingInitial) return;

    setState(() {
      _jumpLoadingInitial = true;
      _jumpError = null;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('userId', isEqualTo: widget.session.userId);

      final snap = await baseQuery
          .where(
            'createdAt',
            isLessThanOrEqualTo: Timestamp.fromDate(_endOfDay(date)),
          )
          .orderBy('createdAt', descending: true)
          .limit(_jumpPageSize)
          .get();

      final docs = snap.docs;
      setState(() {
        _jumpDocs
          ..clear()
          ..addAll(docs);
        _jumpHasMoreOlder = docs.length == _jumpPageSize;
        _jumpHasMoreNewer = true;
      });
    } catch (e) {
      setState(() {
        _jumpError = e;
      });
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingInitial = false;
        });
      }
    }
  }

  Future<void> _loadMoreOlder() async {
    if (_jumpLoadingOlder || !_jumpHasMoreOlder) return;
    if (_jumpDocs.isEmpty) return;

    final oldestTs = _createdAtOf(_jumpDocs.last);
    if (oldestTs == null) return;

    setState(() {
      _jumpLoadingOlder = true;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('userId', isEqualTo: widget.session.userId);

      final snap = await baseQuery
          .where('createdAt', isLessThan: oldestTs)
          .orderBy('createdAt', descending: true)
          .limit(_jumpPageSize)
          .get();

      final docs = snap.docs;
      setState(() {
        _jumpDocs.addAll(docs);
        _jumpHasMoreOlder = docs.length == _jumpPageSize;
      });
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingOlder = false;
        });
      }
    }
  }

  Future<void> _loadMoreNewer() async {
    if (_jumpLoadingNewer || !_jumpHasMoreNewer) return;
    if (_jumpDocs.isEmpty) return;

    final newestTs = _createdAtOf(_jumpDocs.first);
    if (newestTs == null) return;

    setState(() {
      _jumpLoadingNewer = true;
    });

    try {
      final baseQuery = FirebaseFirestore.instance
          .collection('posts')
          .where('userId', isEqualTo: widget.session.userId);

      final snap = await baseQuery
          .where('createdAt', isGreaterThan: newestTs)
          .orderBy('createdAt', descending: false)
          .limit(_jumpPageSize)
          .get();

      final docsAsc = snap.docs;
      final docsDesc = docsAsc.reversed.toList();

      final hadClients = _scrollController.hasClients;
      final beforeOffset = hadClients ? _scrollController.offset : 0.0;
      final nearTop = hadClients && beforeOffset <= 140;

      setState(() {
        _jumpDocs.insertAll(0, docsDesc);
        _jumpHasMoreNewer = docsAsc.length == _jumpPageSize;
      });

      if (nearTop) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          final max = _scrollController.position.maxScrollExtent;
          _scrollController.jumpTo((beforeOffset + 260).clamp(0.0, max));
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _jumpLoadingNewer = false;
        });
      }
    }
  }

  void _onScroll() {
    if (_jumpToDate == null) return;
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasPixels || !pos.hasContentDimensions) return;

    if (pos.pixels <= 220) {
      unawaited(_loadMoreNewer());
    }
    if (pos.pixels >= pos.maxScrollExtent - 260) {
      unawaited(_loadMoreOlder());
    }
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

  @override
  Widget build(BuildContext context) {
    final baseQuery = FirebaseFirestore.instance
        .collection('posts')
        .where('userId', isEqualTo: widget.session.userId)
        .orderBy('createdAt', descending: true);
    final personalFeedStream = baseQuery.snapshots();

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Your Posts',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: Color(0xFF1D123D),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Jump to date',
            onPressed: _pickJumpDate,
            icon: const Icon(Icons.calendar_month_outlined),
          ),
        ],
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: personalFeedStream,
        builder: (context, snapshot) {
          if (_jumpToDate != null) {
            final jumpBannerDate = _jumpToDate!;

            if (_jumpDateKey != _dayKey(jumpBannerDate) &&
                !_jumpLoadingInitial) {
              unawaited(_loadJumpInitial());
            }

            if (_jumpLoadingInitial && _jumpDocs.isEmpty) {
              return const Center(child: CircularProgressIndicator());
            }

            if (_jumpError != null && _jumpDocs.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Could not load your personal feed for that date.\n$_jumpError',
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }

            final docs = _jumpDocs;

            if (docs.isEmpty) {
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECE4FF),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFE6DAFF)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Showing from ${_formatShortDate(jumpBannerDate)}',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1D123D),
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          TextButton(
                            onPressed: _clearJumpDate,
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No posts found on or before ${_formatShortDate(jumpBannerDate)}.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }

            final groupedPosts =
                <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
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

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECE4FF),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFE6DAFF)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Showing from ${_formatShortDate(jumpBannerDate)}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1D123D),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_jumpLoadingNewer || _jumpLoadingOlder)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        TextButton(
                          onPressed: _clearJumpDate,
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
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
                          Text(
                            _formatDayHeader(dayDate),
                            style: const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1D123D),
                            ),
                          ),
                          const SizedBox(height: 10),
                          ...dayPosts.map((postDoc) {
                            final post = postDoc.data();
                            final groupName =
                                (post['groupName'] as String?) ?? 'Unknown group';
                            final caption = (post['caption'] as String?) ?? '';
                            final imageUrl = (post['imageUrl'] as String?) ?? '';
                            final prompt = (post['prompt'] as String?) ?? '';
                            final timestamp = post['createdAt'] as Timestamp?;
                            final postedAt = timestamp?.toDate();
                            final postId = postDoc.id;
                            final postOwnerId = post['userId'] as String? ?? '';
                            final likeCount = (post['likeCount'] as int?) ?? 0;
                            final likedBy =
                                List<String>.from((post['likedBy'] as List?) ?? []);
                            final isLiked =
                                likedBy.contains(widget.session.userId);
                            final isOwnPost =
                                postOwnerId == widget.session.userId;

                            return Container(
                              width: double.infinity,
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(color: const Color(0xFFE6DAFF)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          groupName,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF6D4AFF),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      if (postedAt != null)
                                        Text(
                                          _formatTime(postedAt),
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade700,
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (prompt.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      prompt,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.grey.shade800,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 12),
                                  if (caption.isNotEmpty)
                                    Text(
                                      caption,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        height: 1.3,
                                        color: Color(0xFF1D123D),
                                      ),
                                    ),
                                  if (caption.isNotEmpty)
                                    const SizedBox(height: 12),
                                  if (imageUrl.isNotEmpty)
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(20),
                                      child: Image.network(
                                        imageUrl,
                                        width: double.infinity,
                                        height: 240,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  if (imageUrl.isNotEmpty)
                                    const SizedBox(height: 12),
                                  Row(
                                    children: [
                                      IconButton(
                                        onPressed: isOwnPost
                                            ? null
                                            : () => toggleLikeOnPost(
                                                  postId: postId,
                                                  currentUserId:
                                                      widget.session.userId,
                                                ),
                                        icon: Icon(
                                          isLiked
                                              ? Icons.favorite
                                              : Icons.favorite_border,
                                          color: isLiked
                                              ? Colors.redAccent
                                              : Colors.grey.shade700,
                                        ),
                                      ),
                                      Text(
                                        '$likeCount',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.grey.shade700,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        likeCount == 1 ? 'like' : 'likes',
                                        style: TextStyle(
                                          fontSize: 14,
                                          color: Colors.grey.shade700,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (isOwnPost)
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton(
                                        onPressed: () async {
                                          await FirebaseFirestore.instance
                                              .collection('posts')
                                              .doc(postId)
                                              .delete();
                                        },
                                        child: const Text(
                                          'Delete',
                                          style: TextStyle(color: Colors.red),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }).toList(),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          }

          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Could not load your personal feed:\n${snapshot.error}',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          final docs = snapshot.data?.docs ?? [];

          if (docs.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'You have not posted anything yet.',
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }

          final groupedPosts =
              <String, List<QueryDocumentSnapshot<Map<String, dynamic>>>>{};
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

          final jumpBannerDate = _jumpToDate;

          return Column(
            children: [
              if (jumpBannerDate != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECE4FF),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFE6DAFF)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Showing from ${_formatShortDate(jumpBannerDate)}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1D123D),
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: _clearJumpDate,
                          child: const Text('Clear'),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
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
                  Text(
                    _formatDayHeader(dayDate),
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1D123D),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ...dayPosts.map((postDoc) {
                    final post = postDoc.data();
                    final groupName =
                        (post['groupName'] as String?) ?? 'Unknown group';
                    final caption = (post['caption'] as String?) ?? '';
                    final imageUrl = (post['imageUrl'] as String?) ?? '';
                    final prompt = (post['prompt'] as String?) ?? '';
                    final timestamp = post['createdAt'] as Timestamp?;
                    final postedAt = timestamp?.toDate();
                    final postId = postDoc.id;
                    final postOwnerId = post['userId'] as String? ?? '';
                    final likeCount = (post['likeCount'] as int?) ?? 0;
                    final likedBy =
                        List<String>.from((post['likedBy'] as List?) ?? []);
                    final isLiked = likedBy.contains(widget.session.userId);
                    final isOwnPost = postOwnerId == widget.session.userId;

                    return Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: const Color(0xFFE6DAFF)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.group_outlined,
                                color: Color(0xFF8C6CFF),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  groupName,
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
                          if (prompt.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(
                              'Prompt: $prompt',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.grey.shade700,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ],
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
                                errorBuilder: (context, error, stackTrace) {
                                  return Container(
                                    height: 180,
                                    color: const Color(0xFFF1EBFF),
                                    alignment: Alignment.center,
                                    child: const Text('Could not load image'),
                                  );
                                },
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),

                          Row(
                            children: [
                              IconButton(
                                onPressed: isOwnPost
                                    ? null
                                    : () => toggleLikeOnPost(
                                          postId: postId,
                                          currentUserId: widget.session.userId,
                                        ),
                                icon: Icon(
                                  isLiked ? Icons.favorite : Icons.favorite_border,
                                  color: isLiked ? Colors.redAccent : Colors.grey.shade700,
                                ),
                              ),
                              Text(
                                '$likeCount',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                likeCount == 1 ? 'like' : 'likes',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ],
                          ),

                          PostRepliesSection(
                            postId: postId,
                            session: widget.session,
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              );
            },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class ProfilePage extends StatefulWidget {
  final AppSession session;
  final AppAuth auth;

  const ProfilePage({
    super.key,
    required this.session,
    required this.auth,
  });

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  bool _isDeleting = false;
  final ImagePicker _picker = ImagePicker();

  void _goToHome(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: HomePage(
          session: widget.session,
          auth: widget.auth,
        ),
        slideFromRight: false,
      ),
    );
  }

  void _goToGroups(BuildContext context) {
    Navigator.of(context).pushReplacement(
      SlidePageRoute(
        page: GroupsPage(
          session: widget.session,
          auth: widget.auth,
        ),
        slideFromRight: false,
      ),
    );
  }

  void _goToPersonalFeed(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PersonalFeedPage(
          session: widget.session,
        ),
      ),
    );
  }

  Future<void> _updateProfileFields(Map<String, dynamic> fields) async {
    final userDoc = FirebaseFirestore.instance
        .collection('users')
        .doc(widget.session.userId);

    try {
      await userDoc.set({
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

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
            .doc(widget.session.userId)
            .delete();

        await widget.auth.signOut();

        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const AuthGate()),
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

  Future<String> _uploadProfilePicture(XFile file) async {
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final key = 'profile-photos/${widget.session.userId}/$timestamp.jpg';
    final bytes = await file.readAsBytes();
    return S3StorageService.uploadBytes(
      bytes: bytes,
      key: key,
      contentType: 'image/jpeg',
    );
  }

  Future<void> _pickAndUploadProfilePhoto() async {
    final picked = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
    );
    if (picked == null) return;

    try {
      final photoUrl = await _uploadProfilePicture(picked);
      if (photoUrl.trim().isEmpty) {
        throw StateError('S3 upload returned an empty URL.');
      }
      await _updateProfileFields({'profilePicture': photoUrl});
      await _syncProfilePhotoToPosts(photoUrl);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Failed to upload photo. Please try again.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _syncProfilePhotoToPosts(String photoUrl) async {
    final postsSnap = await FirebaseFirestore.instance
        .collection('posts')
        .where('userId', isEqualTo: widget.session.userId)
        .get();

    if (postsSnap.docs.isEmpty) return;

    final batch = FirebaseFirestore.instance.batch();
    for (final postDoc in postsSnap.docs) {
      batch.update(postDoc.reference, {
        'userPhotoUrl': photoUrl,
      });
    }
    await batch.commit();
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
        await _updateProfileFields({
          isFirstName ? 'firstName' : 'lastName': result,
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
        .doc(widget.session.userId);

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

        final firstName = (data?['firstName'] as String?) ?? '';
        final lastName = (data?['lastName'] as String?) ?? '';

        final combinedName = [firstName, lastName]
            .where((part) => part.trim().isNotEmpty)
            .join(' ')
            .trim();

        final fullName = combinedName.isNotEmpty
            ? combinedName
            : (widget.session.googleAccount?.displayName ??
                widget.session.firebaseUser?.displayName ??
                '');

        final email = (data?['email'] as String?) ?? widget.session.email;
        final userPostsStream = FirebaseFirestore.instance
            .collection('posts')
            .where('userId', isEqualTo: widget.session.userId)
            .orderBy('createdAt', descending: true)
            .snapshots();
        final groupsCount =
            (data?['groups'] is List) ? (data?['groups'] as List).length : 0;
        final photoUrl =
            (data?['profilePicture'] as String?) ?? widget.session.photoUrl;
        final initial = (fullName.isNotEmpty
                ? fullName[0]
                : (email.isNotEmpty ? email[0] : 'U'))
            .toUpperCase();

        return Scaffold(
          backgroundColor: Colors.transparent,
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
                                  ? SizedBox.expand(
                                      child: Image.network(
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
                            onPressed: _pickAndUploadProfilePhoto,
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
                          child: InkWell(
                            borderRadius: BorderRadius.circular(24),
                            onTap: () => _goToGroups(context),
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
                                  const SizedBox(height: 4),
                                  const Text(
                                    'View groups',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF8C6CFF),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: StreamBuilder<
                              QuerySnapshot<Map<String, dynamic>>>(
                            stream: FirebaseFirestore.instance
                                .collection('posts')
                                .where('userId',
                                    isEqualTo: widget.session.userId)
                                .orderBy('createdAt', descending: true)
                                .snapshots(),
                            builder: (context, postsSnap) {
                              if (postsSnap.hasError) {
                                return InkWell(
                                  borderRadius: BorderRadius.circular(24),
                                  onTap: () => _goToPersonalFeed(context),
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
                                    child: const Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          '!',
                                          style: TextStyle(
                                            fontSize: 28,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFFE57373),
                                          ),
                                        ),
                                        SizedBox(height: 4),
                                        Text('Posts'),
                                        SizedBox(height: 4),
                                        Text(
                                          'Error loading',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFF8C6CFF),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }

                              final postsCount =
                                  postsSnap.data?.docs.length ?? 0;

                              return InkWell(
                                borderRadius: BorderRadius.circular(24),
                                onTap: () => _goToPersonalFeed(context),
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
                                      const SizedBox(height: 4),
                                      const Text(
                                        'View feed',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF8C6CFF),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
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
                                  Color(0xFFFFF8E1),
                                  Color(0xFFFFF3CD),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Builder(builder: (_) {
                                  final effective = _effectiveStreak(
                                    data?['personalStreak'] as int?,
                                    data?['lastPersonalPostDate'] as String?,
                                  );
                                  if (effective == 0) {
                                    return const Text(
                                      '—',
                                      style: TextStyle(
                                        fontSize: 28,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFFFFB300),
                                      ),
                                    );
                                  }
                                  return Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(
                                        Icons.bolt,
                                        size: 28,
                                        color: Color(0xFFFFB300),
                                      ),
                                      Text(
                                        '$effective',
                                        style: const TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFFFFB300),
                                        ),
                                      ),
                                    ],
                                  );
                                }),
                                const SizedBox(height: 4),
                                Text(
                                  'Streak',
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: Colors.grey.shade700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'days in a row',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.grey.shade500,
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
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: const Color(0xFFE8DFFF),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'First name',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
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
                                    ],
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
                          ),
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: const Color(0xFFE8DFFF),
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Last name',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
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
                                    ],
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
                          ),
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8F5FF),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: const Color(0xFFE8DFFF),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.mail_outline,
                                  size: 18,
                                  color: Color(0xFF8C6CFF),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Email',
                                        style: TextStyle(
                                          fontSize: 13,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        email,
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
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
                          await widget.auth.signOut();
                          if (!mounted) return;
                          Navigator.of(context).pushAndRemoveUntil(
                            MaterialPageRoute(
                              builder: (_) => const AuthGate(),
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
          bottomNavigationBar: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('notifications')
                .where('toUserId', isEqualTo: widget.session.userId)
                .where('read', isEqualTo: false)
                .snapshots(),
            builder: (context, unreadSnap) {
              final unreadCount = unreadSnap.data?.docs.length ?? 0;
              return BottomNavigationBar(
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
                items: [
                  BottomNavigationBarItem(
                    icon: Badge(
                      isLabelVisible: unreadCount > 0,
                      label: Text('$unreadCount'),
                      child: const Icon(Icons.home_outlined),
                    ),
                    label: 'Home',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.group_outlined),
                    label: 'Groups',
                  ),
                  const BottomNavigationBarItem(
                    icon: Icon(Icons.person_outline),
                    activeIcon: Icon(Icons.person),
                    label: 'Profile',
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
