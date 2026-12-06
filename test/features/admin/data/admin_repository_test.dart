import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:veil_core/core/config/app_config.dart';
import 'package:veil_core/features/admin/data/admin_repository.dart';

const FirebaseOptions _testFirebaseOptions = FirebaseOptions(
  apiKey: 'test-api-key',
  appId: '1:1234567890:android:abcdef123456',
  messagingSenderId: '1234567890',
  projectId: 'veil-core-test',
);

class MockFirebasePlatform extends Mock
    with MockPlatformInterfaceMixin
    implements FirebasePlatform {}

class FakeFirebaseAppPlatform extends FirebaseAppPlatform {
  FakeFirebaseAppPlatform()
    : super(defaultFirebaseAppName, _testFirebaseOptions);
}

class FakeFirebaseApp extends Fake implements FirebaseApp {}

class MockFirebaseAuthPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements FirebaseAuthPlatform {}

class MockUserPlatform extends Mock
    with MockPlatformInterfaceMixin
    implements UserPlatform {}

class FakeUserMetadata extends Fake implements UserMetadata {
  @override
  DateTime? get creationTime => DateTime(2025, 1, 1);

  @override
  DateTime? get lastSignInTime => DateTime(2025, 1, 2);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  HttpOverrides? previousHttpOverrides;
  late MockFirebasePlatform firebasePlatform;
  late FakeFirebaseAppPlatform firebaseAppPlatform;
  late MockFirebaseAuthPlatform firebaseAuthPlatform;
  late AdminRepository repository;

  late int nextStatusCode;
  late String nextBody;
  String? lastMethod;
  String? lastPath;
  String? lastAuthHeader;
  String? lastContentType;
  Map<String, dynamic>? lastJsonBody;

  setUpAll(() async {
    registerFallbackValue(FakeFirebaseApp());

    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) async {
      lastMethod = request.method;
      lastPath = request.uri.path;
      lastAuthHeader = request.headers.value(HttpHeaders.authorizationHeader);
      lastContentType = request.headers.contentType?.mimeType;

      final bodyText = await utf8.decoder.bind(request).join();
      lastJsonBody = bodyText.isNotEmpty
          ? json.decode(bodyText) as Map<String, dynamic>
          : null;

      request.response
        ..statusCode = nextStatusCode
        ..headers.contentType = ContentType.json
        ..write(nextBody);
      await request.response.close();
    });

    await AppConfig.initialize(
      env: 'development',
      appName: 'Bluff',
      customServerUrl: 'ws://127.0.0.1:${server.port}/ws',
      customApiUrl: 'http://127.0.0.1:${server.port}/api',
    );
    AppConfig.instance.load();

    firebasePlatform = MockFirebasePlatform();
    firebaseAppPlatform = FakeFirebaseAppPlatform();
    firebaseAuthPlatform = MockFirebaseAuthPlatform();

    when(() => firebasePlatform.apps).thenReturn([firebaseAppPlatform]);
    when(() => firebasePlatform.app(any())).thenReturn(firebaseAppPlatform);
    when(
      () => firebasePlatform.initializeApp(
        name: any(named: 'name'),
        options: any(named: 'options'),
      ),
    ).thenAnswer((_) async => firebaseAppPlatform);

    FirebasePlatform.instance = firebasePlatform;

    when(
      // ignore: invalid_use_of_protected_member
      () => firebaseAuthPlatform.delegateFor(app: any(named: 'app')),
    ).thenReturn(firebaseAuthPlatform);
    when(
      // ignore: invalid_use_of_protected_member
      () => firebaseAuthPlatform.setInitialValues(
        currentUser: any(named: 'currentUser'),
        languageCode: any(named: 'languageCode'),
      ),
    ).thenReturn(firebaseAuthPlatform);
    when(() => firebaseAuthPlatform.currentUser).thenReturn(null);
    when(
      () => firebaseAuthPlatform.authStateChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());
    when(
      () => firebaseAuthPlatform.idTokenChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());
    when(
      () => firebaseAuthPlatform.userChanges(),
    ).thenAnswer((_) => const Stream<UserPlatform?>.empty());

    FirebaseAuthPlatform.instance = firebaseAuthPlatform;
  });

  tearDownAll(() async {
    await server.close(force: true);
    HttpOverrides.global = previousHttpOverrides;
  });

  MockUserPlatform createUser({String? token = 'admin-token-123'}) {
    final user = MockUserPlatform();
    when(() => user.uid).thenReturn('admin-uid');
    when(() => user.displayName).thenReturn('Admin');
    when(() => user.email).thenReturn('admin@example.com');
    when(() => user.photoURL).thenReturn(null);
    when(() => user.isAnonymous).thenReturn(false);
    when(() => user.isEmailVerified).thenReturn(true);
    when(() => user.metadata).thenReturn(FakeUserMetadata());
    when(() => user.getIdToken(any())).thenAnswer((_) async => token);
    return user;
  }

  setUp(() {
    repository = AdminRepository();
    nextStatusCode = 200;
    nextBody = '{}';
    lastMethod = null;
    lastPath = null;
    lastAuthHeader = null;
    lastContentType = null;
    lastJsonBody = null;
    when(() => firebaseAuthPlatform.currentUser).thenReturn(null);
  });

  group('AdminRepository', () {
    test('ping succeeds on 200', () async {
      nextStatusCode = 200;
      nextBody = '{"ok":true}';

      await expectLater(repository.ping(), completes);
      expect(lastMethod, 'GET');
      expect(lastPath, '/api/admin/ping');
    });

    test('ping throws on non-200 status', () async {
      nextStatusCode = 503;

      await expectLater(
        repository.ping(),
        throwsA(isA<Exception>()),
      );
    });

    test('auth-gated methods throw when currentUser is null', () async {
      when(() => firebaseAuthPlatform.currentUser).thenReturn(null);

      await expectLater(repository.getStats(), throwsException);
      await expectLater(repository.getRooms(), throwsException);
      await expectLater(repository.closeRoom('r1'), throwsException);
      await expectLater(repository.broadcastMessage('hi'), throwsException);
      await expectLater(repository.banUser('u1'), throwsException);
    });

    test('auth-gated methods throw when getIdToken returns null', () async {
      final user = createUser(token: null);
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);

      await expectLater(repository.getStats(), throwsException);
    });

    test('getStats sends Bearer token and parses JSON map on 200', () async {
      final user = createUser(token: 'jwt-stats');
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 200;
      nextBody = json.encode({'activeUsers': 42, 'activeRooms': 7});

      final stats = await repository.getStats();

      expect(lastMethod, 'GET');
      expect(lastPath, '/api/admin/stats');
      expect(lastAuthHeader, 'Bearer jwt-stats');
      expect(stats['activeUsers'], 42);
      expect(stats['activeRooms'], 7);
    });

    test('getStats throws on non-200 response', () async {
      final user = createUser();
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 403;

      await expectLater(repository.getStats(), throwsException);
    });

    test('getRooms sends Bearer token and parses JSON list on 200', () async {
      final user = createUser(token: 'jwt-rooms');
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 200;
      nextBody = json.encode([
        {'roomId': 'r1', 'playerCount': 3},
      ]);

      final rooms = await repository.getRooms();

      expect(lastMethod, 'GET');
      expect(lastPath, '/api/admin/rooms');
      expect(lastAuthHeader, 'Bearer jwt-rooms');
      expect(rooms, hasLength(1));
      expect((rooms.first as Map<String, dynamic>)['roomId'], 'r1');
    });

    test('getRooms throws on non-200 response', () async {
      final user = createUser();
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 500;

      await expectLater(repository.getRooms(), throwsException);
    });

    test('closeRoom sends POST with Bearer token and roomId body', () async {
      final user = createUser(token: 'jwt-close');
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 200;

      await repository.closeRoom('room-abc');

      expect(lastMethod, 'POST');
      expect(lastPath, '/api/admin/rooms/close');
      expect(lastAuthHeader, 'Bearer jwt-close');
      expect(lastContentType, 'application/json');
      expect(lastJsonBody, {'roomId': 'room-abc'});
    });

    test('closeRoom throws on non-200 response', () async {
      final user = createUser();
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 404;

      await expectLater(repository.closeRoom('missing'), throwsException);
    });

    test('broadcastMessage sends POST with Bearer token and message body', () async {
      final user = createUser(token: 'jwt-broadcast');
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 200;

      await repository.broadcastMessage('Maintenance at midnight');

      expect(lastMethod, 'POST');
      expect(lastPath, '/api/admin/broadcast');
      expect(lastAuthHeader, 'Bearer jwt-broadcast');
      expect(lastContentType, 'application/json');
      expect(lastJsonBody, {'message': 'Maintenance at midnight'});
    });

    test('broadcastMessage throws on non-200 response', () async {
      final user = createUser();
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 401;

      await expectLater(repository.broadcastMessage('msg'), throwsException);
    });

    test('banUser sends POST with Bearer token and userId body', () async {
      final user = createUser(token: 'jwt-ban');
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 200;

      await repository.banUser('bad-user-1');

      expect(lastMethod, 'POST');
      expect(lastPath, '/api/admin/users/ban');
      expect(lastAuthHeader, 'Bearer jwt-ban');
      expect(lastContentType, 'application/json');
      expect(lastJsonBody, {'userId': 'bad-user-1'});
    });

    test('banUser throws on non-200 response', () async {
      final user = createUser();
      when(() => firebaseAuthPlatform.currentUser).thenReturn(user);
      nextStatusCode = 403;

      await expectLater(repository.banUser('u1'), throwsException);
    });
  });
}
