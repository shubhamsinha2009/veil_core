import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:veil_core/features/admin/data/admin_repository.dart';
import 'package:veil_core/features/admin/presentation/bloc/admin_bloc.dart';

class MockAdminRepository extends Mock implements AdminRepository {}

void main() {
  late MockAdminRepository mockRepository;

  final sampleStats = <String, dynamic>{'activeUsers': 12, 'activeRooms': 3};
  final sampleRooms = <dynamic>[
    <String, dynamic>{'roomId': 'room-1', 'players': 4},
  ];

  setUp(() {
    mockRepository = MockAdminRepository();
  });

  group('AdminBloc', () {
    test('initial state is AdminInitial', () {
      final bloc = AdminBloc(mockRepository);
      expect(bloc.state, isA<AdminInitial>());
      bloc.close();
    });

    blocTest<AdminBloc, AdminState>(
      'emits [AdminLoading, AdminAuthenticated] when AdminLogin succeeds',
      build: () {
        when(() => mockRepository.getStats()).thenAnswer((_) async => sampleStats);
        when(() => mockRepository.getRooms()).thenAnswer((_) async => sampleRooms);
        return AdminBloc(mockRepository);
      },
      act: (bloc) => bloc.add(AdminLogin()),
      expect: () => [
        isA<AdminLoading>(),
        AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      ],
      verify: (_) {
        verify(() => mockRepository.getStats()).called(1);
        verify(() => mockRepository.getRooms()).called(1);
      },
    );

    blocTest<AdminBloc, AdminState>(
      'emits [AdminLoading, AdminError] when AdminLogin fails',
      build: () {
        when(
          () => mockRepository.getStats(),
        ).thenThrow(Exception('Unauthorized'));
        when(() => mockRepository.getRooms()).thenAnswer((_) async => sampleRooms);
        return AdminBloc(mockRepository);
      },
      act: (bloc) => bloc.add(AdminLogin()),
      expect: () => [
        isA<AdminLoading>(),
        isA<AdminError>().having(
          (e) => e.message,
          'message',
          contains('Authorization Failed'),
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'LoadAdminData does nothing when unauthenticated',
      build: () => AdminBloc(mockRepository),
      act: (bloc) => bloc.add(LoadAdminData()),
      expect: () => <AdminState>[],
      verify: (_) {
        verifyNever(() => mockRepository.getStats());
        verifyNever(() => mockRepository.getRooms());
      },
    );

    blocTest<AdminBloc, AdminState>(
      'LoadAdminData refreshes stats and rooms when AdminAuthenticated',
      build: () {
        when(() => mockRepository.getStats()).thenAnswer(
          (_) async => <String, dynamic>{'activeUsers': 20, 'activeRooms': 5},
        );
        when(() => mockRepository.getRooms()).thenAnswer(
          (_) async => <dynamic>[
            <String, dynamic>{'roomId': 'room-2', 'players': 2},
          ],
        );
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(LoadAdminData()),
      expect: () => [
        AdminAuthenticated(
          stats: const <String, dynamic>{'activeUsers': 20, 'activeRooms': 5},
          rooms: const <dynamic>[
            <String, dynamic>{'roomId': 'room-2', 'players': 2},
          ],
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'LoadAdminData emits AdminError when refresh fails',
      build: () {
        when(() => mockRepository.getStats()).thenThrow(Exception('Network error'));
        when(() => mockRepository.getRooms()).thenAnswer((_) async => sampleRooms);
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(LoadAdminData()),
      expect: () => [
        isA<AdminError>().having(
          (e) => e.message,
          'message',
          contains('Failed to refresh data'),
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'CloseRoomEvent closes room and triggers LoadAdminData',
      build: () {
        when(() => mockRepository.closeRoom('room-1')).thenAnswer((_) async {});
        when(() => mockRepository.getStats()).thenAnswer((_) async => sampleStats);
        when(() => mockRepository.getRooms()).thenAnswer((_) async => const []);
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(CloseRoomEvent('room-1')),
      expect: () => [
        AdminAuthenticated(stats: sampleStats, rooms: const []),
      ],
      verify: (_) {
        verify(() => mockRepository.closeRoom('room-1')).called(1);
        verify(() => mockRepository.getStats()).called(1);
        verify(() => mockRepository.getRooms()).called(1);
      },
    );

    blocTest<AdminBloc, AdminState>(
      'CloseRoomEvent emits AdminError when closeRoom throws',
      build: () {
        when(
          () => mockRepository.closeRoom('room-1'),
        ).thenThrow(Exception('Not found'));
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(CloseRoomEvent('room-1')),
      expect: () => [
        isA<AdminError>().having(
          (e) => e.message,
          'message',
          contains('Failed to close room'),
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'BroadcastMessageEvent calls repository without changing state',
      build: () {
        when(
          () => mockRepository.broadcastMessage('Server maintenance'),
        ).thenAnswer((_) async {});
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(BroadcastMessageEvent('Server maintenance')),
      expect: () => <AdminState>[],
      verify: (_) {
        verify(
          () => mockRepository.broadcastMessage('Server maintenance'),
        ).called(1);
      },
    );

    blocTest<AdminBloc, AdminState>(
      'BroadcastMessageEvent emits AdminError on failure',
      build: () {
        when(
          () => mockRepository.broadcastMessage(any()),
        ).thenThrow(Exception('Forbidden'));
        return AdminBloc(mockRepository);
      },
      act: (bloc) => bloc.add(BroadcastMessageEvent('Hello')),
      expect: () => [
        isA<AdminError>().having(
          (e) => e.message,
          'message',
          contains('Broadcast failed'),
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'BanUserEvent bans user and triggers LoadAdminData',
      build: () {
        when(() => mockRepository.banUser('user-99')).thenAnswer((_) async {});
        when(() => mockRepository.getStats()).thenAnswer((_) async => sampleStats);
        when(() => mockRepository.getRooms()).thenAnswer((_) async => sampleRooms);
        return AdminBloc(mockRepository);
      },
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(BanUserEvent('user-99')),
      verify: (_) {
        verify(() => mockRepository.banUser('user-99')).called(1);
        verify(() => mockRepository.getStats()).called(1);
      },
    );

    blocTest<AdminBloc, AdminState>(
      'BanUserEvent emits AdminError on failure',
      build: () {
        when(
          () => mockRepository.banUser('user-99'),
        ).thenThrow(Exception('Ban error'));
        return AdminBloc(mockRepository);
      },
      act: (bloc) => bloc.add(BanUserEvent('user-99')),
      expect: () => [
        isA<AdminError>().having(
          (e) => e.message,
          'message',
          contains('Ban failed'),
        ),
      ],
    );

    blocTest<AdminBloc, AdminState>(
      'AdminLogout emits AdminInitial',
      build: () => AdminBloc(mockRepository),
      seed: () => AdminAuthenticated(stats: sampleStats, rooms: sampleRooms),
      act: (bloc) => bloc.add(AdminLogout()),
      expect: () => [isA<AdminInitial>()],
    );
  });
}
