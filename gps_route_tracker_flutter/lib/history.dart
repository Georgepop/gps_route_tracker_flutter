import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'routes.dart';

enum RouteAction { view, csv, delete }

// A CSV selection without a specific route exports the whole history.
typedef HistorySelection = (RouteAction, RowData?);

String routeTitle(RowData route) => DateFormat('dd.MM.yyyy HH:mm')
    .format(DateTime.parse(route['started_at'] as String));

Future<void> shareCsv(Stream<String> rows, String name) async {
  final directory = await Directory.systemTemp.createTemp('gps_routes_');
  try {
    final file = File(p.join(directory.path, name));
    await rows.transform(utf8.encoder).pipe(file.openWrite());
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path, mimeType: 'text/csv')]),
    );
  } finally {
    // Android's share provider has its own copy in the app cache.
    await directory.delete(recursive: true);
  }
}

Future<bool> confirmDelete(BuildContext context, RowData route) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Удалить маршрут и все его точки?'),
      content: Text(routeTitle(route)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Удалить'),
        ),
      ],
    ),
  );
  return result == true;
}

class HistorySheet extends StatelessWidget {
  const HistorySheet({super.key, required this.items, required this.activeId});

  final List<RowData> items;
  final int? activeId;

  @override
  Widget build(BuildContext context) {
    void select(RouteAction action, [RowData? route]) =>
        Navigator.pop<HistorySelection>(context, (action, route));

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .65,
        child: Column(
          children: [
            ListTile(
              title: const Text('История маршрутов',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              subtitle: items.isEmpty
                  ? null
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () => select(RouteAction.csv),
                        icon: const Icon(Icons.file_download_outlined),
                        label: const Text('Экспорт всех маршрутов в CSV'),
                      ),
                    ),
            ),
            if (items.isEmpty)
              const ListTile(title: Text('Пока нет сохранённых маршрутов')),
            Expanded(
              child: ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final route = items[index];
                  final active = route['id'] == activeId;
                  return ListTile(
                    title: Text(routeTitle(route)),
                    subtitle: Text(active
                        ? 'Идёт запись'
                        : '${(route['distance_m'] as num).toStringAsFixed(0)} м'),
                    onTap:
                        active ? null : () => select(RouteAction.view, route),
                    trailing: active
                        ? null
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Экспорт CSV',
                                icon: const Icon(Icons.share),
                                onPressed: () => select(RouteAction.csv, route),
                              ),
                              IconButton(
                                tooltip: 'Удалить',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () =>
                                    select(RouteAction.delete, route),
                              ),
                            ],
                          ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
