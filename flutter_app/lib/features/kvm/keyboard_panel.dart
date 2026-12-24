import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'hid.dart';
import 'kvm_client.dart';

/// Everything a real keyboard can do, from a phone:
///  * a modifier bar (Ctrl, Shift, Alt, Win, AltGr): tap = for the next key / click only, long press = held down
///    until tapped again (Shift+click, Ctrl+click, holding Alt while pressing Tab several times...);
///  * a live typing field: each letter typed on the phone's keyboard goes to the computer at once,
///    Backspace and Enter included;
///  * every special key, as a real key: it stays down while the finger is on it, so the computer
///    auto-repeats it (hold an arrow to move fast in a BIOS menu);
///  * shortcuts, BIOS keys, Linux TTY switching and Magic SysRq (to restart a frozen Linux safely).
class KeyboardPanel extends StatefulWidget {
  const KeyboardPanel({super.key, required this.client, required this.typingFocus});
  final KvmClient client;
  final FocusNode typingFocus;

  @override
  State<KeyboardPanel> createState() => _KeyboardPanelState();
}

class _KeyboardPanelState extends State<KeyboardPanel> {
  static const _sentinel = '​​'; // invisible text, so Backspace on the phone's keyboard always fires
  final _typing = TextEditingController(text: _sentinel);
  int _tab = 0;
  DateTime _lastSkipWarning = DateTime(2000);

  KvmClient get c => widget.client;

  @override
  void initState() {
    super.initState();
    _resetTyping();
  }

  @override
  void dispose() {
    _typing.dispose();
    super.dispose();
  }

  void _resetTyping() {
    _typing.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: _sentinel.length),
    );
  }

  void _onTyped(String v) {
    if (v.length < _sentinel.length && _sentinel.startsWith(v)) {
      for (var i = 0; i < _sentinel.length - v.length; i++) {
        c.tapKey(Hid.backspace);
      }
    } else {
      final added = v.replaceAll('​', '');
      if (added.isNotEmpty) _type(added);
    }
    _resetTyping();
  }

  void _type(String text) {
    final skipped = c.typeText(text);
    if (skipped > 0) _warnSkipped();
  }

  void _warnSkipped() {
    if (DateTime.now().difference(_lastSkipWarning).inSeconds < 4) return;
    _lastSkipWarning = DateTime.now();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Only English letters, digits and symbols can be typed (US layout). '
          'Switch the phone keyboard to English.',
        ),
      ),
    );
  }

  Future<void> _sendTextDialog() async {
    final ctl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Type text on the computer'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: 6,
          minLines: 3,
          decoration: const InputDecoration(
            hintText: 'Text or a command. New lines are sent as Enter.',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final clip = await Clipboard.getData(Clipboard.kTextPlain);
              if (clip?.text != null) ctl.text = clip!.text!;
            },
            child: const Text('Paste'),
          ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, ctl.text), child: const Text('Type it')),
        ],
      ),
    );
    if (text != null && text.isNotEmpty) _type(text);
  }

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Send')),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _modifierBar(),
            _typingRow(),
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  for (final (i, name) in ['Keys', 'F1–F12', 'BIOS', 'Shortcuts', 'System'].indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(name),
                        selected: _tab == i,
                        onSelected: (_) => setState(() => _tab = i),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                ],
              ),
            ),
            // Takes the rest of the control area (the key grid scrolls when it doesn't fit)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: SizedBox(
                  width: double.infinity,
                  child: switch (_tab) {
                    0 => _keysTab(),
                    1 => _fKeysTab(),
                    2 => _biosTab(),
                    3 => _shortcutsTab(),
                    _ => _systemTab(),
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modifierBar() => ListenableBuilder(
    listenable: c,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Row(
        children: [
          for (final m in KvmClient.modifierKeys)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _ModifierKey(
                  label: Hid.modifierName(m),
                  state: c.mods[m]!,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    c.tapModifier(m);
                  },
                  onLongPress: () {
                    HapticFeedback.mediumImpact();
                    c.lockModifier(m);
                  },
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _typingRow() => Padding(
    padding: const EdgeInsets.fromLTRB(8, 4, 8, 6),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            controller: _typing,
            focusNode: widget.typingFocus,
            onChanged: _onTyped,
            onSubmitted: (_) {
              c.tapKey(Hid.enter);
              _resetTyping();
              widget.typingFocus.requestFocus();
            },
            onEditingComplete: () {}, // keep the phone keyboard open after Enter
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword, // no word suggestions on Android
            textInputAction: TextInputAction.send,
            decoration: const InputDecoration(
              isDense: true,
              prefixIcon: Icon(Icons.keyboard),
              hintText: 'Tap here and type – keys go straight to the computer',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton.filledTonal(
          tooltip: 'Type a longer text / paste',
          onPressed: _sendTextDialog,
          icon: const Icon(Icons.content_paste_go),
        ),
      ],
    ),
  );

  Widget _grid(List<Widget> keys) => Wrap(spacing: 6, runSpacing: 6, children: keys);

  Widget _key(String label, int usage, {IconData? icon, double width = 58}) => _HoldKey(
    label: label,
    icon: icon,
    width: width,
    onDown: () => c.pressKey(usage),
    onUp: () => c.releaseKey(usage),
  );

  Widget _combo(String label, List<int> usages, {String? confirm, double width = 104}) => _HoldKey(
    label: label,
    width: width,
    onDown: () {},
    onUp: () async {
      if (confirm != null && !await _confirm(label, confirm)) return;
      c.combo(usages);
    },
  );

  Widget _keysTab() => _grid([
    _key('Esc', Hid.esc),
    _key('Tab', Hid.tab),
    _key('Enter', Hid.enter, icon: Icons.keyboard_return),
    _key('Bksp', Hid.backspace, icon: Icons.backspace_outlined),
    _key('Del', Hid.delete),
    _key('Ins', Hid.insert),
    _key('Home', Hid.home),
    _key('End', Hid.end),
    _key('PgUp', Hid.pageUp),
    _key('PgDn', Hid.pageDown),
    _key('↑', Hid.up, icon: Icons.keyboard_arrow_up),
    _key('↓', Hid.down, icon: Icons.keyboard_arrow_down),
    _key('←', Hid.left, icon: Icons.keyboard_arrow_left),
    _key('→', Hid.right, icon: Icons.keyboard_arrow_right),
    _key('Space', Hid.space, width: 122),
    _key('PrtSc', Hid.printScreen),
    _key('Menu', Hid.menu),
    _key('Caps', Hid.capsLock),
    _key('Pause', Hid.pause),
    _key('ScrLk', Hid.scrollLock),
  ]);

  Widget _fKeysTab() => _grid([for (var i = 1; i <= 12; i++) _key('F$i', Hid.f(i))]);

  Widget _biosTab() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'Lenovo M93p: F1 = BIOS setup, F12 = boot menu. Press right after power-on, a few times.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      const SizedBox(height: 6),
      _grid([
        _key('F1', Hid.f(1)),
        _key('F2', Hid.f(2)),
        _key('F10', Hid.f(10)),
        _key('F12', Hid.f(12)),
        _key('Del', Hid.delete),
        _key('Esc', Hid.esc),
        _key('Enter', Hid.enter, icon: Icons.keyboard_return),
        _key('↑', Hid.up, icon: Icons.keyboard_arrow_up),
        _key('↓', Hid.down, icon: Icons.keyboard_arrow_down),
        _key('←', Hid.left, icon: Icons.keyboard_arrow_left),
        _key('→', Hid.right, icon: Icons.keyboard_arrow_right),
        _key('+', 0x2E),
        _key('−', 0x2D),
        _key('PgUp', Hid.pageUp),
        _key('PgDn', Hid.pageDown),
        _key('Space', Hid.space),
      ]),
    ],
  );

  Widget _shortcutsTab() {
    final ctrl = Hid.lCtrl, alt = Hid.lAlt, win = Hid.lGui, shift = Hid.lShift;
    int l(String ch) => Hid.letter(ch);
    return _grid([
      _combo('Ctrl+C', [ctrl, l('c')], width: 82),
      _combo('Ctrl+V', [ctrl, l('v')], width: 82),
      _combo('Ctrl+X', [ctrl, l('x')], width: 82),
      _combo('Ctrl+Z', [ctrl, l('z')], width: 82),
      _combo('Ctrl+Y', [ctrl, l('y')], width: 82),
      _combo('Ctrl+A', [ctrl, l('a')], width: 82),
      _combo('Ctrl+S', [ctrl, l('s')], width: 82),
      _combo('Ctrl+F', [ctrl, l('f')], width: 82),
      _combo('Ctrl+L', [ctrl, l('l')], width: 82),
      _combo('Ctrl+D', [ctrl, l('d')], width: 82),
      _combo('Alt+Tab', [alt, Hid.tab]),
      _combo('Alt+F4', [alt, Hid.f(4)]),
      _combo('Shift+Tab', [shift, Hid.tab]),
      _combo('Win+D', [win, l('d')], width: 82),
      _combo('Win+E', [win, l('e')], width: 82),
      _combo('Win+R', [win, l('r')], width: 82),
      _combo('Win+L', [win, l('l')], width: 82),
      _combo('Ctrl+Shift+Esc', [ctrl, shift, Hid.esc], width: 130),
      _combo('Ctrl+Alt+T', [ctrl, alt, l('t')], width: 104),
    ]);
  }

  Widget _systemTab() {
    final ctrl = Hid.lCtrl, alt = Hid.lAlt;
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _grid([
          _combo(
            'Ctrl+Alt+Del',
            [ctrl, alt, Hid.delete],
            confirm: 'Send Ctrl+Alt+Del? On Linux this usually restarts the computer.',
            width: 130,
          ),
          _HoldKey(
            label: 'Release all',
            icon: Icons.back_hand_outlined,
            width: 130,
            onDown: () {},
            onUp: () {
              c.releaseAll();
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('Released every key and mouse button')));
            },
          ),
        ]),
        const SizedBox(height: 8),
        Text('Linux consoles (Ctrl+Alt+F1…F7)', style: small),
        const SizedBox(height: 4),
        _grid([
          for (var i = 1; i <= 7; i++) _combo('TTY$i', [ctrl, alt, Hid.f(i)], width: 62),
        ]),
        const SizedBox(height: 8),
        Text('Magic SysRq – works even when Linux is frozen (Alt+SysRq+key)', style: small),
        const SizedBox(height: 4),
        _grid([
          _HoldKey(
            label: 'Safe reboot (REISUB)',
            icon: Icons.restart_alt,
            width: 190,
            onDown: () {},
            onUp: () async {
              if (!await _confirm(
                'Reboot a frozen Linux?',
                'Sends Alt+SysRq + R, E, I, S, U, B over ~12 seconds: stops programs, syncs and unmounts the '
                    'disks, then reboots. Use only when Linux does not respond.',
              )) {
                return;
              }
              unawaited(c.sysRqReboot());
            },
          ),
          for (final (k, what) in [
            ('s', 'Sync disks'),
            ('u', 'Remount read-only'),
            ('e', 'Terminate all programs'),
            ('i', 'Kill all programs'),
            ('b', 'Reboot NOW (no sync)'),
            ('o', 'Power off NOW'),
          ])
            _HoldKey(
              label: '${k.toUpperCase()} · $what',
              width: 190,
              onDown: () {},
              onUp: () async {
                if (k != 's' && !await _confirm('Alt+SysRq+${k.toUpperCase()}', '$what?')) return;
                c.sysRq(k);
              },
            ),
        ]),
      ],
    );
  }
}

class _ModifierKey extends StatelessWidget {
  const _ModifierKey({required this.label, required this.state, required this.onTap, required this.onLongPress});
  final String label;
  final ModState state;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, fg) = switch (state) {
      ModState.off => (scheme.surfaceContainerHighest, scheme.onSurface),
      ModState.once => (scheme.secondaryContainer, scheme.onSecondaryContainer),
      ModState.locked => (scheme.primary, scheme.onPrimary),
    };
    return Tooltip(
      message: 'Tap: next key only · Long press: hold down',
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          onLongPress: onLongPress,
          child: SizedBox(
            height: 38,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (state == ModState.locked) Icon(Icons.lock, size: 13, color: fg),
                if (state == ModState.locked) const SizedBox(width: 2),
                Text(
                  label,
                  style: TextStyle(color: fg, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A key that is down exactly while the finger is on it.
class _HoldKey extends StatefulWidget {
  const _HoldKey({required this.label, required this.onDown, required this.onUp, this.icon, this.width = 58});
  final String label;
  final IconData? icon;
  final double width;
  final VoidCallback onDown, onUp;

  @override
  State<_HoldKey> createState() => _HoldKeyState();
}

class _HoldKeyState extends State<_HoldKey> {
  bool _down = false;

  void _press() {
    if (_down) return;
    HapticFeedback.selectionClick();
    setState(() => _down = true);
    widget.onDown();
  }

  void _release() {
    if (!_down) return;
    setState(() => _down = false);
    widget.onUp();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Listener(
      onPointerDown: (_) => _press(),
      onPointerUp: (_) => _release(),
      onPointerCancel: (_) => _release(),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 60),
        width: widget.width,
        height: 40,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: _down ? scheme.primary : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: widget.icon != null && widget.label.length <= 2
            ? Icon(widget.icon, size: 20, color: _down ? scheme.onPrimary : scheme.onSurface)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null)
                    Icon(widget.icon, size: 16, color: _down ? scheme.onPrimary : scheme.onSurface),
                  if (widget.icon != null) const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      widget.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: _down ? scheme.onPrimary : scheme.onSurface),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
