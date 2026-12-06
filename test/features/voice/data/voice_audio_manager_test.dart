import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/core/engine/domain/handlers/voice_session_handler.dart';
import 'package:veil_core/features/voice/data/voice_audio_manager.dart';

class MockVoiceSessionHandler extends Mock implements VoiceSessionHandler {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const webrtcChannel = MethodChannel('FlutterWebRTC.Method');
  const pcEventChannel = MethodChannel('FlutterWebRTC/peerConnectionEventpc-1');
  const permissionChannel = MethodChannel(
    'flutter.baseflow.com/permissions/methods',
  );

  late VoiceAudioManager manager;
  late MockVoiceSessionHandler mockSignaling;
  late List<MethodCall> webrtcCalls;
  late List<MethodCall> permissionCalls;
  bool shouldThrowOnCreatePeerConnection = false;

  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      permissionCalls.add(call);
      if (call.method == 'requestPermissions') {
        final permissions = call.arguments as List<dynamic>;
        return <int, int>{for (final p in permissions) p as int: 1};
      }
      if (call.method == 'checkPermissionStatus') {
        return 1;
      }
      return null;
    });

    messenger.setMockMethodCallHandler(pcEventChannel, (call) async => null);

    messenger.setMockMethodCallHandler(webrtcChannel, (call) async {
      webrtcCalls.add(call);
      switch (call.method) {
        case 'createPeerConnection':
          if (shouldThrowOnCreatePeerConnection) {
            throw PlatformException(
              code: 'PC_ERROR',
              message: 'Failed to create peer connection',
            );
          }
          return <String, dynamic>{'peerConnectionId': 'pc-1'};
        case 'getUserMedia':
          return <String, dynamic>{
            'streamId': 'stream-1',
            'audioTracks': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'track-1',
                'kind': 'audio',
                'label': 'Mic',
                'enabled': true,
              },
            ],
            'videoTracks': <Map<String, dynamic>>[],
          };
        case 'addTrack':
          return <String, dynamic>{
            'senderId': 'sender-1',
            'ownsTrack': true,
            'active': true,
            'rtpParameters': <String, dynamic>{
              'encodings': <dynamic>[],
              'codecs': <dynamic>[],
              'headerExtensions': <dynamic>[],
              'rtcp': <String, dynamic>{'cname': '', 'reducedSize': false},
            },
            'track': <String, dynamic>{
              'id': 'track-1',
              'kind': 'audio',
              'label': 'Mic',
              'enabled': true,
            },
          };
        case 'createOffer':
          return <String, dynamic>{
            'sdp': 'v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\n',
            'type': 'offer',
          };
        case 'createAnswer':
          return <String, dynamic>{
            'sdp': 'v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\n',
            'type': 'answer',
          };
        case 'setLocalDescription':
        case 'setRemoteDescription':
        case 'addCandidate':
        case 'mediaStreamTrackSetEnable':
        case 'mediaStreamTrackStop':
        case 'mediaStreamDispose':
        case 'peerConnectionClose':
        case 'peerConnectionDispose':
        case 'dispose':
          return null;
        default:
          return null;
      }
    });
  });

  setUp(() async {
    webrtcCalls = [];
    permissionCalls = [];
    shouldThrowOnCreatePeerConnection = false;
    manager = VoiceAudioManager();
    mockSignaling = MockVoiceSessionHandler();
    when(() => mockSignaling.sendVoiceSDP(any())).thenReturn(null);
    when(() => mockSignaling.sendVoiceICE(any())).thenReturn(null);
    await manager.dispose();
    webrtcCalls.clear();
  });

  tearDown(() async {
    await manager.dispose();
  });

  group('VoiceAudioManager', () {
    test('initialize requests mic permission, creates peer connection, gets media, and sends offer SDP', () async {
      await manager.initialize(mockSignaling);

      expect(
        permissionCalls.any(
          (c) =>
              c.method == 'requestPermissions' &&
              (c.arguments as List).contains(7),
        ),
        isTrue,
      );

      final methodNames = webrtcCalls.map((c) => c.method).toList();
      expect(methodNames, contains('createPeerConnection'));
      expect(methodNames, contains('getUserMedia'));
      expect(methodNames, contains('addTrack'));
      expect(methodNames, contains('createOffer'));
      expect(methodNames, contains('setLocalDescription'));

      verify(
        () => mockSignaling.sendVoiceSDP({
          'sdp': 'v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\n',
          'type': 'offer',
        }),
      ).called(1);
    });

    test('handleOffer sets remote description, creates answer, and sends answer SDP', () async {
      await manager.initialize(mockSignaling);
      webrtcCalls.clear();

      await manager.handleOffer({
        'sdp': 'v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\n',
        'type': 'offer',
      });

      final methodNames = webrtcCalls.map((c) => c.method).toList();
      expect(methodNames, contains('setRemoteDescription'));
      expect(methodNames, contains('createAnswer'));
      expect(methodNames, contains('setLocalDescription'));

      verify(
        () => mockSignaling.sendVoiceSDP({
          'sdp': 'v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\n',
          'type': 'answer',
        }),
      ).called(1);
    });

    test('handleAnswer sets remote description on peer connection', () async {
      await manager.initialize(mockSignaling);
      webrtcCalls.clear();

      await manager.handleAnswer({
        'sdp': 'v=0\r\no=- 3 3 IN IP4 127.0.0.1\r\n',
        'type': 'answer',
      });

      expect(
        webrtcCalls.any((c) => c.method == 'setRemoteDescription'),
        isTrue,
      );
    });

    test('handleCandidate adds ICE candidate to peer connection', () async {
      await manager.initialize(mockSignaling);
      webrtcCalls.clear();

      await manager.handleCandidate({
        'candidate': 'candidate:1 1 UDP 2122260223 127.0.0.1 50000 typ host',
        'sdpMid': '0',
        'sdpMLineIndex': 0,
      });

      expect(webrtcCalls.any((c) => c.method == 'addCandidate'), isTrue);
    });

    test('toggleMic flips local audio track enabled state', () async {
      await manager.initialize(mockSignaling);
      webrtcCalls.clear();

      manager.toggleMic();
      manager.toggleMic();
      await Future<void>.delayed(Duration.zero);

      final enableCalls = webrtcCalls
          .where(
            (c) =>
                c.method == 'mediaStreamTrackSetEnable' ||
                c.method == 'trackSetEnable' ||
                c.method == 'setMicrophoneMute' ||
                c.method.toLowerCase().contains('enable'),
          )
          .toList();
      expect(enableCalls, hasLength(2));
      final args0 = enableCalls[0].arguments as Map<dynamic, dynamic>;
      final args1 = enableCalls[1].arguments as Map<dynamic, dynamic>;
      expect(args0['enabled'] ?? args0['enable'], isFalse);
      expect(args1['enabled'] ?? args1['enable'], isTrue);
    });

    test('dispose stops tracks, disposes local stream, and closes/disposes peer connection', () async {
      await manager.initialize(mockSignaling);
      webrtcCalls.clear();

      await manager.dispose();

      final methodNames = webrtcCalls.map((c) => c.method).toList();
      expect(
        methodNames,
        anyOf(contains('trackDispose'), contains('mediaStreamTrackStop')),
      );
      expect(
        methodNames,
        anyOf(contains('streamDispose'), contains('mediaStreamDispose')),
      );
      expect(methodNames, contains('peerConnectionClose'));
      expect(methodNames, contains('peerConnectionDispose'));
    });

    test('initialize invokes onError callback when peer connection creation fails', () async {
      shouldThrowOnCreatePeerConnection = true;
      String? capturedMessage;
      dynamic capturedError;

      await manager.initialize(
        mockSignaling,
        onError: (msg, err) {
          capturedMessage = msg;
          capturedError = err;
        },
      );

      expect(capturedMessage, 'Voice initialization failed');
      expect(capturedError, isNotNull);
    });
  });
}
