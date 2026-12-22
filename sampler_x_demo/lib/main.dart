import 'package:flutter/material.dart';

import 'src/audio.dart';
import 'src/library.dart';
import 'src/loop_player.dart';
import 'src/pages/envelope_loop_page.dart';
import 'src/pages/instruments_page.dart';
import 'src/pages/processing_page.dart';
import 'src/pages/self_test_page.dart';
import 'src/pages/sequencer_page.dart';

void main() => runApp(const SamplerXDemoApp());

class SamplerXDemoApp extends StatelessWidget {
  const SamplerXDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sampler X Demo',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.deepOrange, useMaterial3: true),
      darkTheme: ThemeData(colorSchemeSeed: Colors.deepOrange, brightness: Brightness.dark, useMaterial3: true),
      home: const LoaderScreen(),
    );
  }
}

/// Loads and processes the sample library, then shows the app.
class LoaderScreen extends StatefulWidget {
  const LoaderScreen({super.key});

  @override
  State<LoaderScreen> createState() => _LoaderScreenState();
}

class _LoaderScreenState extends State<LoaderScreen> {
  double _progress = 0;
  String _file = '';
  SampleLibrary? _lib;
  Object? _error;

  @override
  void initState() {
    super.initState();
    SampleLibrary.load(onProgress: (p, f) {
      if (mounted) {
        setState(() {
          _progress = p;
          _file = f;
        });
      }
    }).then((lib) {
      if (mounted) setState(() => _lib = lib);
    }, onError: (Object e) {
      if (mounted) setState(() => _error = e);
    });
  }

  @override
  Widget build(BuildContext context) {
    final lib = _lib;
    if (lib != null) return HomeScreen(library: lib);
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Sampler X', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 24),
            if (_error != null)
              Text('Failed to load samples: $_error', style: const TextStyle(color: Colors.red))
            else ...[
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              Text('Decoding and processing samples… $_file'),
            ],
          ]),
        ),
      ),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.library});
  final SampleLibrary library;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _player = WavPlayer();
  final _loopPlayer = LoopPlayer();
  // Web: open with ?selftest=1 to run the self tests automatically (results
  // are also printed to the console as "SELFTEST ..." lines).
  // Native: build with --dart-define=SELFTEST=true for the same behaviour.
  final bool _autoTest =
      Uri.base.queryParameters['selftest'] == '1' || const bool.fromEnvironment('SELFTEST');
  late int _tab = _autoTest ? 4 : 0;

  @override
  void dispose() {
    _player.dispose();
    _loopPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.library;
    final pages = [
      InstrumentsPage(library: lib, player: _player),
      ProcessingPage(library: lib, player: _player),
      EnvelopeLoopPage(library: lib, player: _player),
      SequencerPage(library: lib, player: _player, loopPlayer: _loopPlayer),
      SelfTestPage(library: lib, autoRun: _autoTest),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sampler X Demo'),
        actions: [
          IconButton(
            tooltip: 'Stop all sound',
            icon: const Icon(Icons.stop_circle_outlined),
            onPressed: () {
              _player.stop();
              _loopPlayer.stop();
            },
          ),
        ],
      ),
      body: SafeArea(child: IndexedStack(index: _tab, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.piano), label: 'Play'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'Process'),
          NavigationDestination(icon: Icon(Icons.show_chart), label: 'Env/Loop'),
          NavigationDestination(icon: Icon(Icons.queue_music), label: 'Sequence'),
          NavigationDestination(icon: Icon(Icons.fact_check), label: 'Self test'),
        ],
      ),
    );
  }
}
