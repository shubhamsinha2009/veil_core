import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_bloc.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_event.dart';
import 'package:veil_core/core/notifications/bloc/app_notification_state.dart';

void main() {
  group('AppNotificationBloc', () {
    test('initial state is NotificationIdle', () {
      final bloc = AppNotificationBloc();
      expect(bloc.state, const NotificationIdle());
      bloc.close();
    });

    blocTest<AppNotificationBloc, AppNotificationState>(
      'emits NotificationShowing with default 4s duration on ShowNotification',
      build: AppNotificationBloc.new,
      act: (bloc) => bloc.add(
        const ShowNotification(
          message: 'Generic notice',
          severity: NotificationSeverity.critical,
          actionLabel: 'VIEW',
        ),
      ),
      expect: () => [
        const NotificationShowing(
          message: 'Generic notice',
          severity: NotificationSeverity.critical,
          duration: Duration(seconds: 4),
          actionLabel: 'VIEW',
        ),
      ],
    );

    blocTest<AppNotificationBloc, AppNotificationState>(
      'emits NotificationShowing for ShowErrorNotification with actionLabel',
      build: AppNotificationBloc.new,
      act: (bloc) => bloc.add(
        ShowErrorNotification(
          'Connection failed',
          duration: const Duration(seconds: 2),
          actionLabel: 'RETRY',
          onAction: () {},
        ),
      ),
      expect: () => [
        const NotificationShowing(
          message: 'Connection failed',
          severity: NotificationSeverity.error,
          duration: Duration(seconds: 2),
          actionLabel: 'RETRY',
        ),
      ],
    );

    blocTest<AppNotificationBloc, AppNotificationState>(
      'emits NotificationShowing for ShowSuccessNotification, ShowInfoNotification, and ShowWarningNotification',
      build: AppNotificationBloc.new,
      act: (bloc) {
        bloc
          ..add(const ShowSuccessNotification('Saved'))
          ..add(const ShowInfoNotification('FYI'))
          ..add(const ShowWarningNotification('Careful'));
      },
      expect: () => [
        const NotificationShowing(
          message: 'Saved',
          severity: NotificationSeverity.success,
        ),
        const NotificationShowing(
          message: 'FYI',
          severity: NotificationSeverity.info,
        ),
        const NotificationShowing(
          message: 'Careful',
          severity: NotificationSeverity.warning,
        ),
      ],
    );

    blocTest<AppNotificationBloc, AppNotificationState>(
      'emits NotificationIdle on DismissNotification',
      build: AppNotificationBloc.new,
      seed: () => const NotificationShowing(
        message: 'Active',
        severity: NotificationSeverity.info,
      ),
      act: (bloc) => bloc.add(const DismissNotification()),
      expect: () => [const NotificationIdle()],
    );
  });
}
