import 'package:flutter/material.dart';

import '../library.dart';
import '../self_test.dart';

/// Runs every automated check against the real samples and lists results.
class SelfTestPage extends StatefulWidget {
  const SelfTestPage({super.key, required this.library, this.autoRun = false});
  final SampleLibrary library;
  final bool autoRun;

  @override
  State<SelfTestPage> createState() => _SelfTestPageState();
}

class _Result {
  _Result(this.name);
  final String name;
  bool? passed;
  String detail = '';
  int ms = 0;
}

class _SelfTestPageState extends State<SelfTestPage> {
  List<_Result> _results = [];
  bool _running = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoRun) WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
  }

  Future<void> _runAll() async {
    final cases = buildSelfTests(widget.library);
    setState(() {
      _running = true;
      _results = [for (final c in cases) _Result(c.name)];
    });
    for (var i = 0; i < cases.length; i++) {
      // Let the UI show the "running" state before heavy work.
      await Future<void>.delayed(const Duration(milliseconds: 16));
      final sw = Stopwatch()..start();
      try {
        final detail = await cases[i].run();
        _results[i]
          ..passed = true
          ..detail = detail;
      } catch (e) {
        _results[i]
          ..passed = false
          ..detail = '$e';
      }
      _results[i].ms = sw.elapsedMilliseconds;
      debugPrint('SELFTEST ${_results[i].passed! ? 'PASS' : 'FAIL'} ${cases[i].name}: ${_results[i].detail}');
      if (mounted) setState(() {});
    }
    final failed = _results.where((r) => r.passed == false).length;
    debugPrint('SELFTEST DONE ${_results.length - failed}/${_results.length} passed');
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final passed = _results.where((r) => r.passed == true).length;
    final done = _results.where((r) => r.passed != null).length;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        FilledButton.icon(
          key: const Key('runSelfTests'),
          onPressed: _running ? null : _runAll,
          icon: const Icon(Icons.play_circle),
          label: const Text('Run all tests'),
        ),
        const SizedBox(width: 16),
        if (_results.isNotEmpty) Text('$passed / ${_results.length} passed${_running ? ' · running $done…' : ''}'),
      ]),
      const SizedBox(height: 8),
      for (final r in _results)
        Card(
          child: ListTile(
            leading: r.passed == null
                ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(r.passed! ? Icons.check_circle : Icons.error,
                    color: r.passed! ? Colors.green : Colors.red),
            title: Text(r.name),
            subtitle: Text(r.passed == null ? '' : '${r.detail}  (${r.ms} ms)'),
          ),
        ),
    ]);
  }
}
