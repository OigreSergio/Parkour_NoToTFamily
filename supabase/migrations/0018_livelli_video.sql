-- ============================================================================
-- 0018 — Difficoltà e tipo di movimento dei video.
--
-- L'app li mostra e ci costruisce sopra le categorie, ma le colonne non
-- esistevano: ogni video risultava di livello 1 e ogni categoria era vuota.
-- Si può rieseguire.
-- ============================================================================
alter table public.videos
  add column if not exists difficulty     int check (difficulty between 1 and 10),
  add column if not exists trick_category text check (trick_category in
    ('flips', 'basics', 'vaults', 'wall_tricks', 'bar_tricks', 'ground_tricks', 'other'));

comment on column public.videos.difficulty is
  'Da 1 a 10. NULL = nessuno l''ha valutata: l''app non mostra un numero inventato.';
