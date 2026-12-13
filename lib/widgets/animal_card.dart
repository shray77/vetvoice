import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../models/drug.dart';
import '../utils/app_theme.dart';

/// Карточка выбора животного
class AnimalCard extends StatelessWidget {
  final Animal animal;
  final bool isSelected;
  final VoidCallback onTap;

  const AnimalCard({
    super.key,
    required this.animal,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: isSelected ? AppTheme.safeGreen.withOpacity(0.1) : AppTheme.white,
          borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
          border: Border.all(
            color: isSelected ? AppTheme.safeGreen : AppTheme.backgroundGray,
            width: isSelected ? 2 : 1,
          ),
          boxShadow: isSelected ? AppTheme.greenGlow : AppTheme.softShadow,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Эмодзи животного
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: isSelected
                    ? AppTheme.safeGreen.withOpacity(0.15)
                    : AppTheme.backgroundGray,
                borderRadius: BorderRadius.circular(AppTheme.radiusMedium),
              ),
              child: Center(
                child: SvgPicture.asset(
                  _getAnimalIcon(animal.id),
                  width: 32,
                  height: 32,
                  colorFilter: ColorFilter.mode(
                    isSelected ? AppTheme.safeGreen : AppTheme.textSecondary,
                    BlendMode.srcIn,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Название
            Text(
              animal.name,
              style: TextStyle(
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected ? AppTheme.safeGreen : AppTheme.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  /// Глиф вида животного — категорийный код (датавиз-исключение DS:
  /// Material-фауны нет, вид кодируется своим контурным SVG).
  String _getAnimalIcon(String id) {
    switch (id) {
      case 'dog':
        return 'assets/icons/animals/animal_dog.svg';
      case 'cat':
        return 'assets/icons/animals/animal_cat.svg';
      case 'cattle':
        return 'assets/icons/animals/animal_cattle.svg';
      case 'sheep':
        return 'assets/icons/animals/animal_sheep.svg';
      case 'pig':
        return 'assets/icons/animals/animal_pig.svg';
      case 'horse':
        return 'assets/icons/animals/animal_horse.svg';
      case 'poultry':
        return 'assets/icons/animals/animal_poultry.svg';
      case 'bees':
        return 'assets/icons/animals/animal_bee.svg';
      case 'fur_animals':
        return 'assets/icons/animals/animal_fur.svg';
      case 'rabbit':
        return 'assets/icons/animals/animal_rabbit.svg';
      case 'camel':
        return 'assets/icons/animals/animal_camel.svg';
      default:
        return 'assets/icons/animals/animal_paw.svg';
    }
  }
}
