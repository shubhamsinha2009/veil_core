import 'package:flutter_test/flutter_test.dart';
import 'package:veil_core/core/error/failure.dart';
import 'package:veil_core/core/error/global_error_handler.dart';

void main() {
  group('GlobalErrorHandler', () {
    test('handle processes Failure and arbitrary errors without throwing', () {
      expect(
        () => GlobalErrorHandler.handle(
          const NetworkFailure('Timeout'),
          StackTrace.current,
        ),
        returnsNormally,
      );

      expect(
        () => GlobalErrorHandler.handle(
          StateError('Unexpected state'),
          StackTrace.current,
        ),
        returnsNormally,
      );

      expect(
        () => GlobalErrorHandler.handle(Object(), StackTrace.current),
        returnsNormally,
      );
    });
  });
}
