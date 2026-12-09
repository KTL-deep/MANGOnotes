import 'package:flutter/material.dart';

class InkSheet extends StatefulWidget {
  final List<dynamic> strokes;
  final bool ru;
  const InkSheet({super.key, required this.strokes, this.ru = false});
  @override
  State<InkSheet> createState() => _InkSheetState();
}

class _InkSheetState extends State<InkSheet> {
  late List<dynamic> lines;
  Map<String, dynamic>? current;
  Color color = const Color(0xff292721);
  double width = 2.5;
  bool eraser = false;
  @override
  void initState() {
    super.initState();
    lines = widget.strokes.map((s) => Map<String, dynamic>.from(s)).toList();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(24),
    child: SizedBox(
      width: 900,
      height: 650,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 16, 0),
            child: Row(
              children: [
                Text(
                  widget.ru ? 'Рисунок' : 'Sketch',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.pop(context, lines),
                  child: Text(widget.ru ? 'Готово' : 'Done'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: 370,
                child: Row(
                  children: [
                    for (final c in [
                      const Color(0xff292721),
                      const Color(0xffc28b15),
                      const Color(0xff577d6a),
                      const Color(0xff6a77a4),
                      const Color(0xffb35d52),
                    ])
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: InkWell(
                          onTap: () => setState(() {
                            color = c;
                            eraser = false;
                          }),
                          child: Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: color == c && !eraser
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 3,
                              ),
                              boxShadow: color == c && !eraser
                                  ? [BoxShadow(color: c, spreadRadius: 2)]
                                  : null,
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: widget.ru ? 'Ластик' : 'Eraser',
                      onPressed: () => setState(() => eraser = !eraser),
                      isSelected: eraser,
                      icon: const Icon(Icons.auto_fix_normal_outlined),
                    ),
                    SizedBox(
                      width: 100,
                      child: Slider(
                        value: width,
                        min: 1,
                        max: 10,
                        onChanged: (v) => setState(() => width = v),
                      ),
                    ),
                    IconButton(
                      tooltip: widget.ru ? 'Отменить штрих' : 'Undo stroke',
                      onPressed: lines.isEmpty
                          ? null
                          : () => setState(() => lines.removeLast()),
                      icon: const Icon(Icons.undo),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) => Listener(
                onPointerDown: (e) {
                  setState(() {
                    current = {
                      'color': eraser ? 0xfffffdf7 : color.toARGB32(),
                      'width': eraser ? width * 5 : width,
                      'points': <dynamic>[
                        [
                          e.localPosition.dx / c.maxWidth,
                          e.localPosition.dy / c.maxHeight,
                          e.pressure > 0 ? e.pressure : 1.0,
                        ],
                      ],
                    };
                    lines.add(current);
                  });
                },
                onPointerMove: (e) {
                  if (current != null)
                    setState(() {
                      (current!['points'] as List).add([
                        e.localPosition.dx / c.maxWidth,
                        e.localPosition.dy / c.maxHeight,
                        e.pressure > 0 ? e.pressure : 1.0,
                      ]);
                    });
                },
                onPointerUp: (_) => current = null,
                onPointerCancel: (_) => current = null,
                child: ClipRect(
                  child: CustomPaint(
                    painter: InkPainter(lines, grid: true),
                    size: Size.infinite,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Text(
              widget.ru
                  ? 'Рисуйте пером, пальцем или мышью. Толщина зависит от нажима.'
                  : 'Draw with your pen, finger, or mouse. Pen pressure controls line weight.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    ),
  );
}

class InkPainter extends CustomPainter {
  final List<dynamic> lines;
  final bool grid;
  InkPainter(this.lines, {this.grid = false});
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xfffffdf7),
    );
    if (grid) {
      final dot = Paint()..color = const Color(0xffe7e2d5);
      for (double x = 24; x < size.width; x += 24) {
        for (double y = 24; y < size.height; y += 24) {
          canvas.drawCircle(Offset(x, y), 0.7, dot);
        }
      }
    }
    for (final s in lines) {
      final points = s['points'] as List;
      final p = Paint()
        ..color = Color(s['color'])
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (int i = 0; i < points.length; i++) {
        final a = points[i];
        final b = points[i == 0 ? 0 : i - 1];
        p.strokeWidth =
            (s['width'] as num).toDouble() *
            (0.5 + (a[2] as num).toDouble().clamp(0, 1));
        canvas.drawLine(
          Offset(b[0] * size.width, b[1] * size.height),
          Offset(a[0] * size.width, a[1] * size.height),
          p,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant InkPainter oldDelegate) => true;
}
