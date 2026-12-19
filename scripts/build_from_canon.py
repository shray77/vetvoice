# Миграция данных vetvoice на канон.
#
# Ядро (доза, концентрация, виды, species_doses, статус) берётся из
# drugs_canonical.json канона; клинические тексты и флаги, которых в
# каноне нет (способ, кратность, курс, противопоказания, показания,
# каренция, fixed_dose, категория, беременность, примечания...),
# сохраняются из текущей drugs_calc.json.
#
# Запуск:
#   python scripts/build_from_canon.py <canon.json> <current drugs_calc.json> <out.json>
import json
import sys

CAN = sys.argv[1] if len(sys.argv) > 1 else r"D:\Temp\opencode\canon-fresh\assets\data\drugs_canonical.json"
CUR = sys.argv[2] if len(sys.argv) > 2 else r"assets\data\drugs_calc.json"
OUT = sys.argv[3] if len(sys.argv) > 3 else r"assets\data\drugs_calc.json"

canon_doc = json.load(open(CAN, encoding="utf-8"))
cur_doc = json.load(open(CUR, encoding="utf-8"))
canon = {r["id"]: r for r in canon_doc["records"]}
cur = {r["id"]: r for r in cur_doc["drugs_calc"]}

CONC_UNIT = {"mg_per_ml": "мг/мл", "iu_per_ml": "МЕ/мл", "iu_per_g": "МЕ/г"}

# Канон чистит словарь видов (Птицы/Куры → Птица); ключи v7.7-слоя
# (fixed_dose, animal_specific) обязаны следовать за animals, иначе
# доза по виду не найдётся и валидатор ругнётся на fixed-dose-key.
SPECIES_ALIASES = {
    "птицы": "Птица",
    "птица": "Птица",
    "куры": "Птица",
    "курицы": "Птица",
    "пчелы": "Пчёлы",
}


def remap_species_keys(mapping):
    if not isinstance(mapping, dict):
        return mapping
    out = {}
    for key, val in mapping.items():
        canon_key = SPECIES_ALIASES.get(str(key).strip().lower().replace("ё", "е"), key)
        if canon_key == key or canon_key not in out:
            out[canon_key] = val
    return out


def num(x):
    """Число из значения базы (там встречаются строки вида '5-10')."""
    if isinstance(x, (int, float)):
        return float(x)
    try:
        return float(str(x).replace(",", "."))
    except (TypeError, ValueError):
        return 0.0

# Поля, которые канон поставляет в новой записи (имена сохраняем наши там,
# где они уже есть).
merged = []
stats = {
    "records": 0,
    "dose_changed": 0,
    "conc_filled": 0,
    "conc_conflict": 0,
    "conc_unit_conflict": 0,
    "conc_unit_conflict_canon_wins": 0,
    "conc_me_filled": 0,
    "conc_me_skipped": 0,
    "fixed_conflict": 0,
    "species_added": 0,
    "missing_in_canon": 0,
}

for cid, c in cur.items():
    k = canon.get(cid)
    if k is None:
        stats["missing_in_canon"] += 1
        merged.append(c)
        continue

    r = dict(c)  # все текущие поля: тексты, флаги, fixed_dose и т.д.

    # --- ядро из канона ---
    r["name"] = k.get("name") or r.get("name")
    r["inn"] = k.get("inn") or r.get("inn")
    if k.get("form"):
        r["form"] = k["form"]
    if k.get("species"):
        r["animals"] = k["species"]
    if isinstance(r.get("fixed_dose"), dict):
        r["fixed_dose"] = remap_species_keys(r["fixed_dose"])
    if isinstance(r.get("animal_specific"), dict):
        r["animal_specific"] = remap_species_keys(r["animal_specific"])

    dose_kind = k.get("dose_kind")
    if dose_kind == "fixed":
        if num(r.get("dose_per_kg")) > 0:
            stats["fixed_conflict"] += 1
        r["dose_per_kg"] = 0
        r["dose_min"] = 0
        r["dose_max"] = 0
    else:
        new_val = k.get("dose_value") or 0
        if abs(num(r.get("dose_per_kg")) - new_val) > 1e-9:
            stats["dose_changed"] += 1
        r["dose_per_kg"] = new_val
        r["dose_min"] = k.get("dose_min") or new_val
        r["dose_max"] = k.get("dose_max") or new_val
        if k.get("dose_unit"):
            r["dose_unit"] = k["dose_unit"]

    conc = k.get("concentration_value")
    if conc:
        old = num(r.get("concentration"))
        old_unit = r.get("concentration_unit") or ""
        unit = CONC_UNIT.get(k.get("concentration_kind") or "")
        if unit and unit.startswith("МЕ"):
            # МЕ живут в concentration_me; массовое concentration не трогаем
            # (иначе валидатор ловит двойную единицу iu-unit-both-conc).
            if num(r.get("concentration_me")) <= 0 and old <= 0:
                r["concentration_me"] = conc
                stats["conc_me_filled"] += 1
            else:
                stats["conc_me_skipped"] += 1
        elif k.get("concentration_kind") == "percent":
            # Проценты не мг/мл: числовое поле concentration их не держит
            # (валидатор S-1), уезжают в canon_* рядом.
            r["canon_concentration"] = conc
            r["canon_concentration_unit"] = "%"
            stats["conc_conflict"] += 1
        elif old <= 0:
            # У нас концентрации не было — канон её честно нашёл: берём.
            r["concentration"] = conc
            if unit:
                r["concentration_unit"] = unit
            stats["conc_filled"] += 1
        elif unit and old_unit and unit != old_unit:
            # Единицы расходятся. Приоритет:
            #  1) мг/г у порошков/корма — наше (в каноне нет мг/г);
            #  2) упаковочные единицы (доза/флакон, г/упаковка...) — канон
            #     (реальные мг/мл).
            if old_unit != "мг/г":
                r["concentration"] = conc
                r["concentration_unit"] = unit
                stats["conc_unit_conflict_canon_wins"] += 1
            else:
                r["canon_concentration"] = conc
                r["canon_concentration_unit"] = unit
                stats["conc_unit_conflict"] += 1
        elif abs(old - conc) > 1e-9:
            r["canon_concentration"] = conc
            r["canon_concentration_unit"] = unit or old_unit
            stats["conc_conflict"] += 1

    # --- новые структурированные поля канона ---
    r["canon_status"] = k.get("status")
    if k.get("issues"):
        r["canon_issues"] = k["issues"]
    r["dose_kind"] = dose_kind
    r["dose_basis"] = k.get("dose_basis")
    r["concentration_kind"] = k.get("concentration_kind")
    if k.get("species_doses"):
        r["species_doses"] = k["species_doses"]
        stats["species_added"] += 1
    if k.get("volume_per_kg") is not None:
        r["volume_per_kg"] = k["volume_per_kg"]
    if k.get("volume_10kg") is not None:
        r["volume_10kg"] = k["volume_10kg"]
    if k.get("withdrawal"):
        r["canon_withdrawal"] = k["withdrawal"]
    if k.get("unofficial_protocols"):
        r["unofficial_protocols"] = k["unofficial_protocols"]
    if k.get("side_effects"):
        # Объединяем со старыми (канон может быть полнее).
        old = r.get("side_effects") or []
        r["side_effects"] = old + [x for x in k["side_effects"] if x not in old]

    merged.append(r)
    stats["records"] += 1

# Записи, которые есть только в каноне (не должно быть: id-пространство общее).
for cid, k in canon.items():
    if cid not in cur:
        stats["missing_in_canon"] += 1

out_doc = dict(cur_doc)
out_doc["version"] = "8.0-canon"
out_doc["source"] = (
    "drugs_canonical.json (канон: доза/концентрация/виды/species_doses/статус) "
    "+ клинические тексты и флаги из v7.7"
)
out_doc["total_drugs"] = len(merged)
out_doc["drugs_calc"] = merged
json.dump(out_doc, open(OUT, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
print(json.dumps(stats, ensure_ascii=False, indent=1))
print("written:", OUT, "records:", len(merged))
