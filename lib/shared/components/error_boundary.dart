import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:veil_core/shared/components/app_error_widget.dart';

/// A widget that catches Flutter errors in its child sub-tree
/// and displays a fallback error UI instead of crashing the whole app.
class ErrorBoundary extends StatefulWidget {
  final Widget child;
  final VoidCallback? onRetry;

  const ErrorBoundary({super.key, required this.child, this.onRetry});

  @override
  State<ErrorBoundary> createState() => _ErrorBoundaryState();
}

class _ErrorBoundaryState extends State<ErrorBoundary> {
  FlutterErrorDetails? _errorDetails;

  @override
  void initState() {
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    if (_errorDetails != null) {
      return AppErrorWidget(
        message: kDebugMode
            ? 'A UI error occurred: ${_errorDetails!.exception}'
            : 'Something went wrong in this section. Please try again.',
        onRetry: () {
          setState(() {
            _errorDetails = null;
          });
          widget.onRetry?.call();
        },
      );
    }

    return ErrorWidget.builder == _errorBuilder
        ? widget.child
        : ErrorBuilder(builder: _errorBuilder, child: widget.child);
  }

  Widget _errorBuilder(FlutterErrorDetails details) {
    return AppErrorWidget(
      message: kDebugMode
          ? 'Widget error: ${details.exception}'
          : 'Unable to display this section right now.',
      onRetry: widget.onRetry,
    );
  }
}

/// Helper widget to override ErrorWidget.builder locally
class ErrorBuilder extends StatefulWidget {
  final ErrorWidgetBuilder builder;
  final Widget child;

  const ErrorBuilder({super.key, required this.builder, required this.child});

  @override
  State<ErrorBuilder> createState() => _ErrorBuilderState();
}

class _ErrorBuilderState extends State<ErrorBuilder> {
  late ErrorWidgetBuilder _oldBuilder;

  @override
  void initState() {
    super.initState();
    _oldBuilder = ErrorWidget.builder;
    ErrorWidget.builder = widget.builder;
  }

  @override
  void dispose() {
    ErrorWidget.builder = _oldBuilder;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
