import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../utils/cloud_errors.dart';
import 'common.dart';

/// A compact single-field dialog.
///
/// Tapping the confirm button runs [onSubmit] with the trimmed text. Errors
/// thrown by [onSubmit] are shown inline and the dialog stays open; on success
/// the dialog pops with `true`.
class TextPromptDialog extends StatefulWidget {
  const TextPromptDialog({
    super.key,
    required this.title,
    required this.label,
    required this.confirmLabel,
    required this.onSubmit,
    this.description,
    this.helperText,
    this.initialValue,
    this.maxLength,
    this.textCapitalization = TextCapitalization.none,
    this.inputFormatters,
    this.keyboardType,
    this.validator,
    this.fieldKey,
    this.confirmKey,
  });

  final String title;
  final String? description;
  final String label;
  final String? helperText;
  final String confirmLabel;
  final String? initialValue;
  final int? maxLength;
  final TextCapitalization textCapitalization;
  final List<TextInputFormatter>? inputFormatters;
  final TextInputType? keyboardType;
  final FormFieldValidator<String>? validator;
  final Key? fieldKey;
  final Key? confirmKey;

  /// Runs when the user confirms. Throw [CloudException] (or any error) to
  /// display a message in the dialog.
  final Future<void> Function(String value) onSubmit;

  @override
  State<TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<TextPromptDialog> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue ?? '',
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_controller.text.trim());
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = friendlyCloudError(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.description != null) ...[
                Text(
                  widget.description!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                key: widget.fieldKey,
                controller: _controller,
                autofocus: true,
                enabled: !_busy,
                maxLength: widget.maxLength,
                textCapitalization: widget.textCapitalization,
                inputFormatters: widget.inputFormatters,
                keyboardType: widget.keyboardType,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                validator:
                    widget.validator ??
                    (value) => (value == null || value.trim().isEmpty)
                        ? 'This field is required.'
                        : null,
                decoration: InputDecoration(
                  labelText: widget.label,
                  helperText: widget.helperText,
                  counterText: '',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                InlineMessage(message: _error!, isError: true),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: widget.confirmKey,
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
