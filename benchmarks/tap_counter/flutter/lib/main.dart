// The tap counter, Flutter's: a "Tap me" button and a label counting taps,
// the same in every framework's app (benchmarks/README.md). It tells the
// native bench host (MainActivity.kt / AppDelegate.swift, over the "bench"
// channel) when its first content is up and when each new count is.

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

const bench = MethodChannel('bench');

void main() => runApp(const TapCounterApp());

class TapCounterApp extends StatelessWidget {
  const TapCounterApp({super.key});

  @override
  Widget build(BuildContext context) =>
      const MaterialApp(debugShowCheckedModeBanner: false, home: CounterPage());
}

class CounterPage extends StatefulWidget {
  const CounterPage({super.key});

  @override
  State<CounterPage> createState() => _CounterPageState();
}

class _CounterPageState extends State<CounterPage> {
  int count = 0;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addPostFrameCallback((_) => bench.invokeMethod('contentReady'));
  }

  void tapped() {
    setState(() => count += 1);
    SchedulerBinding.instance.addPostFrameCallback((_) => bench.invokeMethod('changed', 'tap'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              identifier: 'count',
              child: Text('Tapped $count time${count == 1 ? '' : 's'}',
                  style: const TextStyle(fontSize: 20, color: Colors.grey)),
            ),
            const SizedBox(height: 24),
            Semantics(
              identifier: 'tap',
              button: true,
              child: FilledButton(
                onPressed: tapped,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF5957D6),
                  padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                child: const Text('Tap me', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
