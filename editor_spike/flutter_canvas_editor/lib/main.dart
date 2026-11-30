import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_canvas_editor/flutter_canvas_editor.dart';

void main() => runApp(const CardNovaCanvasSpikeApp());

class CardNovaCanvasSpikeApp extends StatelessWidget {
  const CardNovaCanvasSpikeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CardNova Canvas Engine Spike',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF3157A4), useMaterial3: true),
      home: const CanvasSpikeScreen(),
    );
  }
}

class CanvasSpikeScreen extends StatefulWidget {
  const CanvasSpikeScreen({super.key});

  @override
  State<CanvasSpikeScreen> createState() => _CanvasSpikeScreenState();
}

class _CanvasSpikeScreenState extends State<CanvasSpikeScreen> {
  late final CanvasEditorController controller;
  String documentJson = '';

  @override
  void initState() {
    super.initState();
    controller = CanvasEditorController(
      initialDocument: const DesignDocument(
        id: 'cardnova-id-card-spike',
        version: 1,
        width: 540,
        height: 860,
        nodes: [
          BackgroundNode(
            id: 'background',
            frame: Rect.fromLTWH(0, 0, 540, 860),
            zIndex: 0,
            color: '#FFFFFFFF',
          ),
          TextNode(
            id: 'school-name',
            frame: Rect.fromLTWH(30, 40, 480, 70),
            zIndex: 1,
            text: 'CARDNOVA SCHOOL',
            fontSize: 30,
            fontWeight: 700,
            textAlign: 'center',
            textColor: '#FF1E3A8A',
          ),
          TextNode(
            id: 'student-name',
            frame: Rect.fromLTWH(50, 360, 440, 60),
            zIndex: 2,
            text: 'Student Name',
            fontSize: 26,
            fontWeight: 700,
            textAlign: 'center',
            textColor: '#FF0F172A',
          ),
        ],
      ),
      onDocumentChanged: (doc) {
        documentJson = jsonEncode(doc.toJson());
      },
    );
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> exportPng() async {
    final bytes = await controller.exportToPng(pixelRatio: 2);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('PNG render passed: ${bytes.length} bytes')),
    );
  }

  void showDocumentJson() {
    final json = jsonEncode(controller.document.toJson());
    setState(() => documentJson = json);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Document serialization'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: SelectableText(json)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('CardNova — Canvas Engine Spike A'),
        actions: [
          IconButton(
            tooltip: 'Undo',
            onPressed: controller.state.canUndo ? controller.undo : null,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: 'Redo',
            onPressed: controller.state.canRedo ? controller.redo : null,
            icon: const Icon(Icons.redo),
          ),
          IconButton(
            tooltip: 'Export PNG',
            onPressed: exportPng,
            icon: const Icon(Icons.image_outlined),
          ),
          IconButton(
            tooltip: 'View JSON',
            onPressed: showDocumentJson,
            icon: const Icon(Icons.data_object),
          ),
        ],
      ),
      body: Row(
        children: [
          Expanded(
            child: ColoredBox(
              color: const Color(0xFFE9EDF4),
              child: CanvasEditorWidget(
                controller: controller,
                theme: const CanvasTheme(
                  handleColor: Color(0xFF3157A4),
                  selectionBorderColor: Color(0xFF3157A4),
                  handleSize: 10,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 250,
            child: StreamBuilder<CanvasEditorState>(
              stream: controller.stateStream,
              initialData: controller.state,
              builder: (context, snapshot) {
                final selected = snapshot.data?.selectedNode;
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text('TOOLS', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => controller.addTextNode(text: 'New Text'),
                      icon: const Icon(Icons.text_fields),
                      label: const Text('Add text'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: () => controller.updateBackground('#FFFFF7ED'),
                      icon: const Icon(Icons.format_color_fill),
                      label: const Text('Warm background'),
                    ),
                    const Divider(height: 28),
                    const Text('SELECTION', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Text(selected?.id ?? 'No object selected'),
                    if (selected is TextNode) ...[
                      const SizedBox(height: 8),
                      Text('Text: ${selected.text}'),
                      Text('Font size: ${selected.fontSize.toStringAsFixed(1)}'),
                      OutlinedButton(
                        onPressed: () => controller.updateTextStyle(
                          selected.id,
                          fontSize: selected.fontSize + 2,
                        ),
                        child: const Text('Increase font size'),
                      ),
                      OutlinedButton(
                        onPressed: () => controller.deleteNode(selected.id),
                        child: const Text('Delete selected'),
                      ),
                    ],
                    const Divider(height: 28),
                    const Text('ENGINE GAPS TO VERIFY', style: TextStyle(fontWeight: FontWeight.bold)),
                    const Text('Multi-select, grouping, viewport pan/zoom and custom vector nodes need additional host work.'),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
