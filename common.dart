import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/app_state.dart';
import '../core/util.dart';
import '../data/models.dart';

typedef Tr = String Function(String key, [Map<String, String>? args]);

extension AppCtx on BuildContext {
  /// Use inside build(): rebuilds the screen when the language changes.
  Tr get t => watch<AppState>().tr;

  /// Use inside callbacks / dialogs.
  String tr(String key, [Map<String, String>? args]) => read<AppState>().tr(key, args);

  AppState get app => read<AppState>();
  AppUser get me => read<AppState>().user!;
}

/// Brand colour (logo, default theme). Accent colours below are readable on light AND dark themes.
const Color kBrand = Color(0xFF1E5B45);
const Color kGreen = Color(0xFF2E8B57);
const Color kTurmeric = Color(0xFFE0A100);
const Color kDebt = Color(0xFFD0453D);

/// Theme colours the owner/workers can pick on their own phone.
const Map<String, Color> kPalettes = {
  'green': Color(0xFF1E5B45),
  'blue': Color(0xFF1F5FA8),
  'terracotta': Color(0xFFB4532A),
  'plum': Color(0xFF7B3F8C),
  'slate': Color(0xFF3D5A6C),
  'gold': Color(0xFF9A6B00),
  'indigo': Color(0xFF3F51B5),
};

/// Background of cards/panels: white in light mode, a raised surface in dark mode.
Color panel(BuildContext c) {
  final t = Theme.of(c);
  return t.brightness == Brightness.dark ? t.colorScheme.surfaceContainerHigh : Colors.white;
}

InputDecoration deco(String label, {String? hint, String? suffix, IconData? icon}) => InputDecoration(
      labelText: label,
      hintText: hint,
      suffixText: suffix,
      prefixIcon: icon == null ? null : Icon(icon),
      filled: true,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );

Widget moneyField(TextEditingController c, String label,
        {ValueChanged<String>? onChanged, String suffix = 'UGX', bool autofocus = false}) =>
    TextField(
      controller: c,
      autofocus: autofocus,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: deco(label, suffix: suffix),
      onChanged: onChanged,
    );

EdgeInsets sheetPadding(BuildContext c) =>
    EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom);

void toast(BuildContext c, String m) {
  ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));
}

String errMsg(BuildContext c, Object e) => e is AppError ? c.tr(e.key) : '${c.tr('error')}: $e';

Future<bool> confirmDialog(BuildContext c, String title, {String? body}) async {
  final r = await showDialog<bool>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: body == null ? null : Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('no'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('yes'))),
      ],
    ),
  );
  return r ?? false;
}

Future<int?> askNumber(BuildContext c, String title, {int initial = 1}) {
  final ctl = TextEditingController(text: '$initial');
  return showDialog<int>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(ctl.text)), child: Text(ctx.tr('ok'))),
      ],
    ),
  );
}

Future<String?> askText(BuildContext c, String title, {String? label}) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: c,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctl, autofocus: true, decoration: deco(label ?? title)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(ctx.tr('ok'))),
      ],
    ),
  );
}

/// Opens WhatsApp (or the browser) with the message ready to send. Returns false if nothing could open it.
Future<bool> shareWhatsApp(String text, {String? phone}) async {
  try {
    final p = (phone == null || phone.isEmpty) ? '' : normPhone(phone);
    final uri = Uri.parse('https://wa.me/$p?text=${Uri.encodeComponent(text)}');
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

class LangChips extends StatelessWidget {
  const LangChips({super.key});
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    const langs = {'en': 'English', 'lg': 'Luganda', 'sw': 'Kiswahili'};
    return Wrap(spacing: 8, runSpacing: 4, children: [
      for (final e in langs.entries)
        ChoiceChip(label: Text(e.value), selected: s.lang == e.key, onSelected: (_) => s.setLang(e.key)),
    ]);
  }
}

class Brand extends StatelessWidget {
  const Brand({super.key});
  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(color: kBrand, borderRadius: BorderRadius.circular(20)),
        alignment: Alignment.center,
        child: const Text('S',
            style: TextStyle(color: kTurmeric, fontSize: 40, fontWeight: FontWeight.w800)),
      ),
      const SizedBox(height: 12),
      const Text('Sseddume Labs',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: kGreen)),
    ]);
  }
}

/// Number box with unit chips (g / kg / tin ...). Reports the quantity in base units.
class QtyInput extends StatefulWidget {
  final List<ProductUnit> units;
  final ValueChanged<int> onChanged;
  final int initialUnit;
  final String? label;

  /// Quick amounts in base units (e.g. 10, 50, 100 grams) shown as one-tap chips.
  final List<int> quick;
  const QtyInput({
    super.key,
    required this.units,
    required this.onChanged,
    this.initialUnit = 0,
    this.label,
    this.quick = const [],
  });
  @override
  State<QtyInput> createState() => _QtyInputState();
}

class _QtyInputState extends State<QtyInput> {
  late int _u = widget.initialUnit.clamp(0, widget.units.length - 1).toInt();
  final _c = TextEditingController();

  /// Reports base units: -1 while the box is empty or invalid, 0 if the user typed 0.
  void _emit() {
    final d = double.tryParse(_c.text.trim().replaceAll(',', '.'));
    if (d == null || d < 0) {
      widget.onChanged(-1);
    } else {
      widget.onChanged((d * widget.units[_u].baseQty).round());
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, children: [
        for (var i = 0; i < widget.units.length; i++)
          ChoiceChip(
            label: Text(widget.units[i].name),
            selected: _u == i,
            onSelected: (_) {
              setState(() => _u = i);
              _emit();
            },
          ),
      ]),
      if (widget.quick.isNotEmpty) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 2, children: [
          for (final q in widget.quick)
            ActionChip(
              label: Text(fmtQty(q, widget.units.first.name)),
              onPressed: () {
                final base = widget.units.indexWhere((u) => u.baseQty == 1);
                setState(() {
                  _u = base < 0 ? 0 : base;
                  _c.text = '$q';
                });
                _emit();
              },
            ),
        ]),
      ],
      const SizedBox(height: 8),
      TextField(
        controller: _c,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: deco(widget.label ?? context.tr('quantity'), suffix: widget.units[_u].name),
        onChanged: (_) => _emit(),
      ),
    ]);
  }
}
