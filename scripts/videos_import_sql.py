#!/usr/bin/env python3
"""Genera l'SQL che carica i video: percorso «Inizia da qui» e catalogo.

Uso: python3 scripts/videos_import_sql.py > import_video.sql
     python3 scripts/videos_import_sql.py --solo-livelli > livelli.sql

I titoli e gli id vengono da `scripts/data/`, verificati uno per uno su YouTube
il 28/08/2026. Rieseguibile: riconosce i video dall'indirizzo. Con
`--solo-livelli` aggiorna soltanto difficoltà e tipo dei video già caricati.
"""

import json
import sys
from pathlib import Path

DATA = Path(__file__).parent / "data"
URL = "https://www.youtube-nocookie.com/watch?v="


def table(rows: list[dict]) -> str:
    """Le righe come testo SQL; il delimitatore non deve comparire nei dati."""
    data = ",\n".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) for r in rows)
    if "$video$" in data:
        raise SystemExit("i dati contengono il delimitatore SQL")
    return f"$video$[\n{data}\n]$video$::jsonb"


def main() -> None:
    stages = json.loads((DATA / "starter_path.json").read_text(encoding="utf-8"))["stages"]
    videos = json.loads((DATA / "tutorial_catalog.json").read_text(encoding="utf-8"))["videos"]
    if "--solo-livelli" not in sys.argv:
        rows = [
            {"title": s["title"], "url": URL + s["youtube_id"], "category": s["category"],
             "level": s["level"], "description": s["description"], "safety_note": s["safety_note"],
             "stage": s["stage"], "is_starter": True, "order_index": s["order_index"]}
            for s in stages if s["youtube_id"]
        ]
        used = {r["url"] for r in rows}
        rows += [
            {"title": v["title"], "url": URL + v["youtube_id"], "category": v["category"],
             "level": v["level"], "description": v["description"], "author": v["source_channel"],
             "is_starter": False}
            for v in videos if URL + v["youtube_id"] not in used
        ]
        print(f"""insert into public.videos (title, url, category, level, description, safety_note, stage, is_starter, order_index,
                           author, status, min_entitlement)
select title, url, category, level, description, safety_note, stage, is_starter, order_index, author, 'approvato', 'free'
from jsonb_to_recordset({table(rows)}) as v(title text, url text, category text, level text, description text, safety_note text, stage text,
                     is_starter boolean, order_index int, author text)
where not exists (select 1 from public.videos x where x.url = v.url or (v.is_starter and x.is_starter and x.stage = v.stage));""")

    levels = [
        {"u": v["youtube_id"], "l": v["level"], "d": v["difficulty"], "t": v["trick_category"]}
        for v in videos
    ]
    print(f"""update public.videos x set level = v.l, difficulty = v.d, trick_category = v.t
from jsonb_to_recordset({table(levels)}) as v(u text, l text, d int, t text)
where x.url = '{URL}' || v.u;""")


if __name__ == "__main__":
    main()
