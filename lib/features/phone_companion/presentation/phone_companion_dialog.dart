/// TV-friendly QR code pairing & Phone Helper dialog using `qr_flutter`.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/phone_companion_server.dart';
import '../domain/companion_models.dart';

class PhoneCompanionDialog extends StatefulWidget {
  const PhoneCompanionDialog({
    super.key,
    required this.server,
  });

  final PhoneCompanionServer server;

  static Future<void> show(BuildContext context, PhoneCompanionServer server) => showDialog<void>(
        context: context,
        builder: (_) => PhoneCompanionDialog(server: server),
      );

  @override
  State<PhoneCompanionDialog> createState() => _PhoneCompanionDialogState();
}

class _PhoneCompanionDialogState extends State<PhoneCompanionDialog> {
  StreamSubscription<CompanionStatus>? _sub;
  late CompanionStatus _status;

  @override
  void initState() {
    super.initState();
    _status = widget.server.status;
    _sub = widget.server.statusStream.listen((next) {
      if (mounted) setState(() => _status = next);
    });
    if (!_status.isRunning) {
      unawaited(widget.server.start());
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = _status.pairingUrl;
    final theme = Theme.of(context);

    return Dialog(
      backgroundColor: const Color(0xFF151922),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: url == null
                    ? const SizedBox(
                        width: 210,
                        height: 210,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : QrImageView(
                        data: url,
                        version: QrVersions.auto,
                        size: 210,
                        backgroundColor: Colors.white,
                      ),
              ),
              const SizedBox(width: 28),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Phone Helper & Remote',
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Scan with your phone on the same Wi-Fi to add extensions, '
                      'upload .cs3 plugins, type searches, or control playback.',
                      style: TextStyle(color: Color(0xFF9CA3AF), height: 1.4),
                    ),
                    const SizedBox(height: 16),
                    _InfoRow(label: 'URL', value: _status.baseUrl ?? 'Starting...'),
                    const SizedBox(height: 6),
                    _InfoRow(label: 'PIN', value: _status.pin ?? '------'),
                    const SizedBox(height: 6),
                    _InfoRow(
                      label: 'Status',
                      value: _status.isRunning
                          ? '${_status.connectedClients} phone(s) connected'
                          : 'Stopped',
                    ),
                    const SizedBox(height: 16),
                    if (_status.recentLogs.isNotEmpty) ...[
                      const Text(
                        'Recent activity',
                        style: TextStyle(color: Color(0xFF60A5FA), fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0B0D12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _status.recentLogs.take(4).join('\n'),
                          style: const TextStyle(
                            color: Color(0xFFD1D5DB),
                            fontFamily: 'monospace',
                            fontSize: 11,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: _status.isRunning ? widget.server.regeneratePin : null,
                          icon: const Icon(Icons.refresh),
                          label: const Text('New PIN'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _status.isRunning
                              ? widget.server.stop()
                              : widget.server.start(),
                          icon: Icon(_status.isRunning ? Icons.stop : Icons.play_arrow),
                          label: Text(_status.isRunning ? 'Stop Server' : 'Start Server'),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          SizedBox(
            width: 58,
            child: Text(
              label,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 13),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
                fontSize: 14,
              ),
            ),
          ),
        ],
      );
}
