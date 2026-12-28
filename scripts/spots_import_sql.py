#!/usr/bin/env python3
"""Genera l'SQL che porta gli spot della demo nel database.

Uso: python3 scripts/spots_import_sql.py > import_spot.sql

Scrive SQL da incollare nel SQL Editor, così l'importazione non richiede la
chiave segreta. Dagli spot community passano solo nome, coordinate, città e
paese. Restano fuori il livello "intermedio" e simili, che erano valori
predefiniti e non valutazioni, e i nomi delle persone che avevano segnalato lo
spot, che non hanno chiesto di comparire su un sito.

Rieseguibile: riconosce gli spot già importati da `external_id`, e salta quelli
che nel database hanno già uno spot a pochi metri.
"""

import json
from pathlib import Path

SOURCE = Path(__file__).parent / "data" / "webapp_fixed_spots.json"


def place(description: str) -> tuple[str, str]:
    """Città e paese dall'inizio della descrizione: «Bilbao, Spagna. …»."""
    head = description.split(". ")[0].rstrip(".")
    city, sep, country = head.rpartition(", ")
    return (city, country) if sep and city != "?" and country != "?" else ("", "")


def main() -> None:
    rows = []
    for spot in json.loads(SOURCE.read_text(encoding="utf-8")):
        base = [spot["id"], spot["name"], spot["lat"], spot["lng"]]
        if spot["status"] == "verified":
            rows.append([*base, "Roma", "Italia", spot["description"], spot["skillLevel"],
                         spot["crowdLevel"], spot["hasFountain"]])
        else:
            rows.append([*base, *place(spot["description"])])
    data = ",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in rows)
    if "$spot$" in data:
        raise SystemExit("i dati contengono il delimitatore SQL")
    print(f"""with righe as (
  select r ->> 0 as external_id, r ->> 1 as name, (r ->> 2)::float8 as lat, (r ->> 3)::float8 as lng,
         nullif(r ->> 4, '') as locality, nullif(r ->> 5, '') as country, coalesce(r ->> 6, '') as description,
         r ->> 7 as skill_level, r ->> 8 as crowd_level, (r ->> 9)::boolean as has_fountain,
         case when jsonb_array_length(r) > 6 then 'verified' else 'community' end as status
  from jsonb_array_elements($spot$[
{data}
]$spot$::jsonb) r
)
insert into public.spots (external_id, name, lat, lng, locality, country, description, skill_level, crowd_level,
                          has_fountain, status, completeness, verified_at)
select external_id, name, lat, lng, locality, country, description, skill_level, crowd_level, has_fountain, status,
       case status when 'verified' then 'verificato' else 'da_completare' end,
       case status when 'verified' then now() end
from righe n
where not exists (select 1 from public.spots s where s.external_id is null
                  and abs(s.lat - n.lat) + abs(s.lng - n.lng) < 0.0003)
on conflict (external_id) do nothing;""")


if __name__ == "__main__":
    main()
