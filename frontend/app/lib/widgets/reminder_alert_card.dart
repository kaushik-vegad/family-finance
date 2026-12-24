import 'package:material_ui/material_ui.dart';

import '../models/reminder_alerts.dart';
import '../services/reminder_alert_service.dart';
import '../theme/app_theme.dart';

/// Turns reminders on, and says what to do when Android does not allow them.
/// Returns whether they are on.
Future<bool> turnOnReminders(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  final service = ReminderAlertService.instance;
  var on = false;
  try {
    on = await service.turnOn();
  } catch (error) {
    messenger.showSnackBar(
        SnackBar(content: Text('Could not turn on reminders: $error')));
    return false;
  }
  messenger.showSnackBar(on
      ? const SnackBar(content: Text('Reminders are on, at 9 am.'))
      : SnackBar(
          content: const Text('Notifications are not allowed for this app.'),
          action: SnackBarAction(
            label: 'Phone settings',
            onPressed: () => service.openPhoneSettings(),
          ),
        ));
  return on;
}

/// "Remind me on this phone": on or off, the hour, and a test.
class ReminderAlertCard extends StatefulWidget {
  const ReminderAlertCard({super.key});

  @override
  State<ReminderAlertCard> createState() => _ReminderAlertCardState();
}

class _ReminderAlertCardState extends State<ReminderAlertCard> {
  final ReminderAlertService _service = ReminderAlertService.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _service.load();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save: $error')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    final messenger = ScaffoldMessenger.of(context);
    final shown = await _service.allowed() && await _service.test();
    if (shown) return;
    messenger.showSnackBar(SnackBar(
      content: const Text('Notifications are not allowed for this app.'),
      action: SnackBarAction(
        label: 'Phone settings',
        onPressed: () => _service.openPhoneSettings(),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (!_service.supported) return const SizedBox.shrink();
    return ValueListenableBuilder<int?>(
      valueListenable: _service.hour,
      builder: (context, hour, _) => SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Remind me on this phone',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 15)),
                      Text('The day before a bill or EMI, and on the day.',
                          style: TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
                Switch(
                  value: hour != null,
                  onChanged: _busy
                      ? null
                      : (on) => _run(() async {
                            if (on) {
                              await turnOnReminders(context);
                            } else {
                              await _service.turnOff();
                            }
                          }),
                ),
              ],
            ),
            if (hour != null)
              Row(
                children: [
                  const Text('Around ', style: TextStyle(fontSize: 13.5)),
                  DropdownButton<int>(
                    value: hour,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final h in {...alertHours, hour}.toList()..sort())
                        DropdownMenuItem(
                            value: h, child: Text(alertHourLabel(h))),
                    ],
                    onChanged: _busy
                        ? null
                        : (h) {
                            if (h != null) _run(() => _service.setHour(h));
                          },
                  ),
                  const Spacer(),
                  TextButton(
                      onPressed: _busy ? null : _test,
                      child: const Text('Try it')),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
