import 'package:canvas_core/canvas_core_runtime.dart';
import 'package:canvas_editor_flutter/canvas_editor_flutter.dart';
import 'package:canvas_editor_flutter/extensions.dart' show EditorShellConfig;
import 'package:canvas_renderer_flutter/canvas_renderer_flutter.dart';
import 'package:material_ui/material_ui.dart';

void main() => runApp(const CardNovaSceneSpikeApp());

final _fonts = BundledFlutterFontLoader(
  fonts: const <BundledFlutterFont>[],
  fallbackFontFamilies: const <String>[],
);

final _resources = CanvasRuntimeResources(
  fonts: _fonts,
  pickerFonts: const <FontPickerItem>[],
  icons: const _EmptyIconCatalog(),
  images: const _EmptyImageResolver(),
);

class _EmptyIconCatalog implements IconCatalogPort {
  const _EmptyIconCatalog();

  @override
  List<IconCatalogItem> get items => const <IconCatalogItem>[];

  @override
  Map<String, ResolvedIcon> get resolveMap => const <String, ResolvedIcon>{};

  @override
  ResolvedIcon? resolve(String iconRef) => null;
}

class _EmptyImageResolver implements CanvasImageAssetResolver {
  const _EmptyImageResolver();

  @override
  Future<Map<String, String>> resolveSources(List<String> sourceRefs) async =>
      const <String, String>{};

  @override
  Future<Map<String, Size2D>> resolveIntrinsicSizes(List<String> sourceRefs) async =>
      const <String, Size2D>{};
}

class CardNovaSceneSpikeApp extends StatelessWidget {
  const CardNovaSceneSpikeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CardNova Scene Editor Spike',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3157A4)),
        useMaterial3: true,
      ),
      home: const SceneSpikeScreen(),
    );
  }
}

class SceneSpikeScreen extends StatelessWidget {
  const SceneSpikeScreen({super.key});

  static final CanvasSceneDocument scene = CanvasSceneDocument(
    artboardSize: const Size2D(540, 860),
    backgroundFill: CanvasFill.solid(0xFFFFFFFF),
    backgroundOpacity: 1,
    children: <Node>[
      Node.path(
        id: 'card-frame',
        name: 'Card background',
        xf: Affine2D.translation(270, 430),
        geometry: RectSource(x: -250, y: -400, width: 500, height: 800, rx: 20, ry: 20),
        appearance: CanvasAppearance(
          foreground: CanvasFill.solid(0xFFFFFFFF),
          stroke: CanvasStroke(color: 0xFF3157A4, width: 3),
        ),
      ),
      Node.text(
        id: 'school-name',
        name: 'School name',
        xf: Affine2D.translation(270, 110),
        text: 'CARDNOVA SCHOOL',
        fontFamily: 'Arial',
        fontWeight: 700,
        fontSize: 30,
        letterSpacing: 0,
        appearance: CanvasAppearance(foreground: CanvasFill.solid(0xFF1E3A8A)),
      ),
      Node.text(
        id: 'student-name',
        name: 'Student name',
        xf: Affine2D.translation(270, 610),
        text: 'Student Name',
        fontFamily: 'Arial',
        fontWeight: 700,
        fontSize: 24,
        letterSpacing: 0,
        appearance: CanvasAppearance(foreground: CanvasFill.solid(0xFF0F172A)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('CardNova — Scene Engine Spike B')),
      body: CanvasSceneEditor(
        initialScene: scene,
        resources: _resources,
        shell: EditorShellConfig.standalone,
        onSceneChanged: (updatedScene) {
          debugPrint('Scene changed: ${updatedScene.children.length} nodes');
        },
      ),
    );
  }
}
