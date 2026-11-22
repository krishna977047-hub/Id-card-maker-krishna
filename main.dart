import 'package:flutter/material.dart';

void main() {
  runApp(const KrishnaApp());
}

class KrishnaApp extends StatelessWidget {
  const KrishnaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Krishna ID Maker',
      theme: ThemeData.dark(),
      home: Scaffold(
        appBar: AppBar(title: const Text('Krishna ID Card Maker PRO')),
        body: const Center(
          child: Text(
            'Shree Krishna Graphics\nApp is Building Successfully!',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }
}

