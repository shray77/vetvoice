import 'dart:async';

import 'package:flutter/material.dart';

import '../services/notes_service.dart';
import '../utils/app_theme.dart';
import '../widgets/common/app_scaffold.dart';

/// SOAP-заметки: S/O/A/P по каждому приёму, локально на устройстве.
/// Перенос между телефоном и ПК — через экран «Передача».
class SoapNotesScreen extends StatefulWidget {
  const SoapNotesScreen({super.key});

  @override
  State<SoapNotesScreen> createState() => _SoapNotesScreenState();
}

class _SoapNotesScreenState extends State<SoapNotesScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(NotesService().init());
  }

  Future<void> _openEditor([SoapNote? note]) async {
    final animal = TextEditingController(text: note?.animal ?? '');
    final s = TextEditingController(text: note?.subjective ?? '');
    final o = TextEditingController(text: note?.objective ?? '');
    final a = TextEditingController(text: note?.assessment ?? '');
    final p = TextEditingController(text: note?.plan ?? '');
    final controllers = [animal, s, o, a, p];
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => Padding(
          padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(note == null ? 'Новая заметка' : 'Заметка',
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                _field(animal, 'Животное / владелец', 1),
                const SizedBox(height: 8),
                _field(s, 'S — субъективно (жалобы, анамнез)', 3),
                const SizedBox(height: 8),
                _field(o, 'O — объективно (осмотр, вес, t°)', 3),
                const SizedBox(height: 8),
                _field(a, 'A — оценка (диагноз)', 2),
                const SizedBox(height: 8),
                _field(p, 'P — план (назначения, контроль)', 3),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Отмена'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        onPressed: () async {
                          final draft = SoapNote(
                            id: note?.id ?? '',
                            createdAt: note?.createdAt ?? 0,
                            updatedAt: 0,
                            animal: animal.text.trim(),
                            subjective: s.text.trim(),
                            objective: o.text.trim(),
                            assessment: a.text.trim(),
                            plan: p.text.trim(),
                          );
                          if (draft.isEmpty) {
                            Navigator.pop(ctx);
                            return;
                          }
                          await NotesService().save(draft);
                          if (ctx.mounted) Navigator.pop(ctx);
                        },
                        child: const Text('Сохранить'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      for (final c in controllers) {
        c.dispose();
      }
    }
  }

  Widget _field(TextEditingController controller, String label, int lines) {
    return TextField(
      controller: controller,
      minLines: 1,
      maxLines: lines,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        border: const OutlineInputBorder(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: 'Заметки SOAP',
      automaticallyImplyLeading: false,
      actions: [
        IconButton(
          onPressed: () => _openEditor(),
          icon: const Icon(Icons.add),
          tooltip: 'Новая заметка',
        ),
      ],
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: ListenableBuilder(
            listenable: NotesService(),
            builder: (context, _) {
              final notes = NotesService().notes;
              if (notes.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.notes_outlined,
                            size: 48, color: AppTheme.textTertiary),
                        const SizedBox(height: 12),
                        Text('Заметок пока нет',
                            style: TextStyle(
                                fontSize: 16,
                                color: AppTheme.textSecondary)),
                        const SizedBox(height: 4),
                        Text(
                          'SOAP: S — жалобы, O — осмотр, A — оценка, P — план.\n'
                          'Хранятся только на этом устройстве.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontSize: 12, color: AppTheme.textTertiary),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => _openEditor(),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Создать заметку'),
                        ),
                      ],
                    ),
                  ),
                );
              }
              return ListView.separated(
                padding: AppScaffold.screenPadding,
                itemCount: notes.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final n = notes[i];
                  final preview = [
                    if (n.assessment.isNotEmpty) 'A: ${n.assessment}',
                    if (n.plan.isNotEmpty) 'P: ${n.plan}',
                    if (n.subjective.isNotEmpty) 'S: ${n.subjective}',
                  ].join(' · ');
                  return Material(
                    color: AppTheme.white,
                    borderRadius:
                        BorderRadius.circular(AppTheme.radiusMedium),
                    child: InkWell(
                      borderRadius:
                          BorderRadius.circular(AppTheme.radiusMedium),
                      onTap: () => _openEditor(n),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(n.formattedDate,
                                          style: TextStyle(
                                              fontSize: 12,
                                              color: AppTheme
                                                  .textTertiary)),
                                      if (n.animal.isNotEmpty) ...[
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(n.animal,
                                              overflow:
                                                  TextOverflow.ellipsis,
                                              style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight:
                                                      FontWeight.w600,
                                                  color: AppTheme
                                                      .textPrimary)),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if (preview.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(preview,
                                        maxLines: 2,
                                        overflow:
                                            TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 13,
                                            color: AppTheme
                                                .textSecondary)),
                                  ],
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => NotesService().remove(n.id),
                              icon: const Icon(Icons.delete_outline,
                                  size: 18),
                              tooltip: 'Удалить',
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
