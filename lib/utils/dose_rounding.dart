/// Перевод рассчитанной дозы в «реальный инструмент»: шприц, таблетки.
///
/// Дозовая математика остаётся точной в ResultCard, а эта подсказка
/// показывает, чем и сколько набирать на практике.
class DoseRounding {
  const DoseRounding._();

  /// Подсказка под основной объём. [unit] — единица результата (мл/г/шт).
  static String? hint(double value, String unit) {
    if (value <= 0 || !value.isFinite) return null;
    final u = unit.toLowerCase();
    if (u.contains('шт') || u.contains('таб')) return _tablets(value);
    if (u.contains('г') && !u.contains('мг')) return _grams(value);
    return _liquid(value);
  }

  static String _tablets(double value) {
    final rounded = (value * 4).round() / 4;
    if (rounded < 0.25) return 'меньше ¼ таблетки';
    final text = _fraction(rounded);
    return rounded == 1 ? '1 таблетка' : '$text таблетки';
  }

  static String _fraction(double value) {
    final whole = value.floor();
    final frac = value - whole;
    final tail = frac == 0.25
        ? '¼'
        : frac == 0.5
            ? '½'
            : frac == 0.75
                ? '¾'
                : '';
    if (whole == 0) return tail;
    return '$whole$tail';
  }

  static String _grams(double value) {
    final rounded = (value * 100).round() / 100;
    return '≈ ${_short(rounded)} г';
  }

  static String _liquid(double ml) {
    if (ml < 0.02) {
      return 'микродоза: ~${(ml * 100).round()} ед. инсулинового шприца';
    }
    final (step, syringe) = switch (ml) {
      < 0.2 => (0.01, '0.3–0.5'),
      < 1 => (0.05, '1'),
      < 3 => (0.1, '3'),
      < 5 => (0.2, '5'),
      < 10 => (0.5, '10'),
      < 20 => (1.0, '20'),
      _ => (2.0, '20–50'),
    };
    final rounded = (ml / step).round() * step;
    return '≈ ${_short(rounded)} мл (шприц $syringe мл)';
  }

  static String _short(double value) {
    if (value == value.roundToDouble()) return value.toStringAsFixed(0);
    return value.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  }
}
