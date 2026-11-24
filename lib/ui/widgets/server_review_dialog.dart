import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../data/services/jellyfin_enhanced_reviews_service.dart';
import '../../l10n/app_localizations.dart';
import '../../util/platform_detection.dart';
import 'overlay_sheet.dart';
import 'seerr/seerr_text_field.dart';

/// Writes, edits or deletes the user's own review of a title on the server:
/// up to five stars in halves, some text, or both.
class ServerReviewDialog extends StatefulWidget {
  const ServerReviewDialog({
    super.key,
    required this.existing,
    required this.onSave,
    required this.onDelete,
  });

  /// The review the user already left, which the dialog starts from.
  final ServerReview? existing;
  final Future<void> Function(String content, double? rating) onSave;
  final Future<void> Function() onDelete;

  static Future<void> show(
    BuildContext context, {
    required ServerReview? existing,
    required Future<void> Function(String content, double? rating) onSave,
    required Future<void> Function() onDelete,
  }) async {
    await showFocusRestoringDialog<void>(
      context: context,
      useRootNavigator: false,
      builder: (_) => ServerReviewDialog(
        existing: existing,
        onSave: onSave,
        onDelete: onDelete,
      ),
    );
  }

  @override
  State<ServerReviewDialog> createState() => _ServerReviewDialogState();
}

class _ServerReviewDialogState extends State<ServerReviewDialog> {
  late final TextEditingController _text;

  /// Out of five, in halves. Zero is no rating.
  late double _rating;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.existing?.content ?? '');
    _text.addListener(() => setState(() {}));
    final rating = widget.existing?.rating;
    _rating = rating == null || !rating.isFinite
        ? 0
        : ((rating * 2).round() / 2).clamp(0, 5).toDouble();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _canSave {
    final text = _text.text.trim();
    return !_saving &&
        text.length <= serverReviewMaxLength &&
        (_rating > 0 || text.isNotEmpty);
  }

  void _setRating(double value) =>
      setState(() => _rating = value.clamp(0, 5).toDouble());

  Future<void> _submit(
    Future<void> Function() mutation,
    String Function(AppLocalizations) failure,
  ) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await mutation();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(failure(AppLocalizations.of(context)))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _stars(AppLocalizations l10n) {
    final formatted = NumberFormat.decimalPattern(
      l10n.localeName,
    ).format(_rating);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Left and Right move half a star, the way the rating dialog does.
        Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (_saving || event is! KeyDownEvent) {
              return KeyEventResult.ignored;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
                _rating > 0) {
              _setRating(_rating - 0.5);
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
                _rating < 5) {
              _setRating(_rating + 0.5);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Semantics(
            label: l10n.personalRatingOutOfFive(formatted),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(5, (index) {
                final remaining = _rating - index;
                final icon = remaining >= 0.75
                    ? Icons.star
                    : remaining >= 0.25
                    ? Icons.star_half
                    : Icons.star_border;
                return GestureDetector(
                  key: ValueKey('server_review_star_$index'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: _saving
                      ? null
                      : (details) {
                          final isHalf = details.localPosition.dx < 22;
                          final value = index + (isHalf ? 0.5 : 1.0);
                          // Tapping the current rating again clears it.
                          _setRating(value == _rating ? 0 : value);
                        },
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Icon(icon, size: 40, color: Colors.amber),
                  ),
                );
              }),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          _rating > 0
              ? l10n.personalRatingOutOfFive(formatted)
              : l10n.serverReviewNoRating,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final existing = widget.existing;
    return AlertDialog(
      title: Text(
        existing == null ? l10n.serverReviewWrite : l10n.serverReviewEdit,
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _stars(l10n),
              const SizedBox(height: 16),
              // The TV build of this field brings its own on-screen keyboard.
              SeerrTextField(
                key: const ValueKey('server_review_text'),
                controller: _text,
                hint: l10n.serverReviewHint,
                maxLines: PlatformDetection.isTV ? 1 : 6,
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '${_text.text.trim().length} / $serverReviewMaxLength',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: _text.text.trim().length > serverReviewMaxLength
                        ? Theme.of(context).colorScheme.error
                        : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (existing != null)
          TextButton.icon(
            onPressed: _saving
                ? null
                : () => _submit(widget.onDelete, (l) => l.serverReviewDeleteFailed),
            icon: const Icon(Icons.delete_outline),
            label: Text(l10n.serverReviewDelete),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _canSave
              ? () => _submit(
                  () => widget.onSave(
                    _text.text.trim(),
                    _rating > 0 ? _rating : null,
                  ),
                  (l) => l.serverReviewSaveFailed,
                )
              : null,
          child: Text(l10n.save),
        ),
      ],
    );
  }
}
