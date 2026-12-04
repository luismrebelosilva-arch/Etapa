-- =====================================================================
-- Etapa. — base de dados (Supabase / Postgres)
-- Corre este ficheiro inteiro no "SQL Editor" do Supabase, uma vez.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- perfis
create table if not exists public.profiles (
  id         uuid primary key references auth.users(id) on delete cascade,
  full_name  text not null check (char_length(full_name) between 3 and 120),
  email      text,
  is_admin   boolean not null default false,
  visibility text not null default 'privado' check (visibility in ('privado','amigos','publico')),
  created_at timestamptz not null default now()
);
-- (para quem já tinha corrido uma versão anterior deste ficheiro)
alter table public.profiles add column if not exists visibility text not null default 'privado'
  check (visibility in ('privado','amigos','publico'));

-- cria o perfil automaticamente quando alguém cria conta
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, email)
  values (new.id,
          coalesce(nullif(trim(new.raw_user_meta_data->>'full_name'), ''), 'Sem nome'),
          new.email);
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users for each row execute function public.handle_new_user();

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from public.profiles where id = auth.uid()), false)
$$;

-- ------------------------------------------------------------ circuitos
create table if not exists public.circuits (
  id          text primary key,
  name        text not null,
  type        text not null check (type in ('superacao','regional','nacional')),
  sport       text not null default 'estrada' check (sport in ('estrada','trail','triatlo','duatlo','ciclismo')),
  description text,
  is_example  boolean not null default true,
  active      boolean not null default true,
  sort        int not null default 0,
  deadline    date,
  created_at  timestamptz not null default now()
);

create table if not exists public.circuit_stages (
  id          text primary key,
  circuit_id  text not null references public.circuits(id) on delete cascade,
  position    int  not null,
  label       text not null,
  min_km      numeric(7,3),          -- distância mínima (vazio = sem mínimo)
  max_km      numeric(7,3),          -- distância máxima (vazio = sem máximo)
  rule        text not null,         -- regra mostrada ao atleta
  unique (circuit_id, position),
  unique (id, circuit_id)
);

-- ------------------------------------------------------------ inscrições
create table if not exists public.enrollments (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  circuit_id text not null references public.circuits(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, circuit_id)
);

-- ------------------------------------------------- pedidos de etapa
create table if not exists public.claims (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.profiles(id) on delete cascade,
  circuit_id      text not null,
  stage_id        text not null,
  race_name       text not null check (char_length(race_name) between 3 and 160),
  race_date       date not null check (race_date <= current_date),
  race_location   text check (race_location is null or char_length(race_location) <= 120),
  distance_km     numeric(7,3) not null check (distance_km > 0 and distance_km < 400),
  bib             text not null check (char_length(bib) between 1 and 20),
  name_on_results text not null check (char_length(name_on_results) between 3 and 120),
  results_url     text not null check (results_url ~* '^https://' and char_length(results_url) <= 1000),
  note            text check (note is null or char_length(note) <= 500),
  status          text not null default 'pendente' check (status in ('pendente','aprovado','rejeitado')),
  official_time   text,
  position        int,
  category        text,
  admin_note      text,
  created_at      timestamptz not null default now(),
  reviewed_at     timestamptz,
  reviewed_by     uuid references public.profiles(id),
  foreign key (stage_id, circuit_id) references public.circuit_stages(id, circuit_id)
);

-- Regra anti-fraude: cada dorsal só pode ser reclamado uma vez por prova
create unique index if not exists claims_unique_bib
  on public.claims (lower(trim(race_name)), race_date, lower(trim(bib)))
  where status <> 'rejeitado';
-- Um pedido ativo por etapa e por atleta
create unique index if not exists claims_one_per_stage
  on public.claims (user_id, stage_id)
  where status <> 'rejeitado';

-- A distância indicada tem de cumprir a regra da etapa
create or replace function public.check_claim_distance()
returns trigger language plpgsql as $$
declare s public.circuit_stages;
begin
  select * into s from public.circuit_stages where id = new.stage_id;
  if s.min_km is not null and new.distance_km < s.min_km - (case when s.max_km is null then 0.3 else 0 end) then
    raise exception 'distancia_fora_da_etapa: %', s.rule;
  end if;
  if s.max_km is not null and new.distance_km > s.max_km then
    raise exception 'distancia_fora_da_etapa: %', s.rule;
  end if;
  return new;
end $$;
drop trigger if exists claims_check_distance on public.claims;
create trigger claims_check_distance before insert on public.claims
  for each row execute function public.check_claim_distance();

-- ---------------------------------------- interesse na medalha física
create table if not exists public.medal_interests (
  user_id    uuid not null references public.profiles(id) on delete cascade,
  circuit_id text not null references public.circuits(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, circuit_id)
);

-- --------------------------------------------------------------- reportes
create table if not exists public.reports (
  id          uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  circuit_id  text references public.circuits(id) on delete set null,
  claim_id    uuid references public.claims(id) on delete set null,
  message     text not null check (char_length(message) between 5 and 2000),
  resolved    boolean not null default false,
  created_at  timestamptz not null default now()
);

-- =====================================================================
-- Segurança (Row Level Security): cada pessoa só vê e mexe no que é seu.
-- =====================================================================
alter table public.profiles        enable row level security;
alter table public.circuits        enable row level security;
alter table public.circuit_stages  enable row level security;
alter table public.enrollments     enable row level security;
alter table public.claims          enable row level security;
alter table public.medal_interests enable row level security;
alter table public.reports         enable row level security;

-- perfis: ler o próprio (admin lê todos). Ninguém altera o nome nem o is_admin pela app.
drop policy if exists "perfil proprio" on public.profiles;
create policy "perfil proprio" on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());

-- circuitos e etapas: públicos para leitura; só admin altera
drop policy if exists "circuitos leitura" on public.circuits;
create policy "circuitos leitura" on public.circuits for select to anon, authenticated using (true);
drop policy if exists "circuitos admin" on public.circuits;
create policy "circuitos admin" on public.circuits for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists "etapas leitura" on public.circuit_stages;
create policy "etapas leitura" on public.circuit_stages for select to anon, authenticated using (true);
drop policy if exists "etapas admin" on public.circuit_stages;
create policy "etapas admin" on public.circuit_stages for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- inscrições
drop policy if exists "inscricoes ler" on public.enrollments;
create policy "inscricoes ler" on public.enrollments for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
drop policy if exists "inscricoes criar" on public.enrollments;
create policy "inscricoes criar" on public.enrollments for insert to authenticated
  with check (user_id = auth.uid());

-- pedidos: o atleta cria (sempre "pendente", sem resultado) e vê os seus; só o admin valida
drop policy if exists "pedidos ler" on public.claims;
create policy "pedidos ler" on public.claims for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists "pedidos criar" on public.claims;
create policy "pedidos criar" on public.claims for insert to authenticated
  with check (
    user_id = auth.uid()
    and status = 'pendente'
    and official_time is null and position is null and category is null
    and admin_note is null and reviewed_at is null and reviewed_by is null
    and exists (select 1 from public.enrollments e
                where e.user_id = auth.uid() and e.circuit_id = claims.circuit_id)
  );

drop policy if exists "pedidos cancelar" on public.claims;
create policy "pedidos cancelar" on public.claims for delete to authenticated
  using (user_id = auth.uid() and status = 'pendente');

drop policy if exists "pedidos validar" on public.claims;
create policy "pedidos validar" on public.claims for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- interesse na medalha física: só depois de completar o circuito
drop policy if exists "interesse ler" on public.medal_interests;
create policy "interesse ler" on public.medal_interests for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists "interesse criar" on public.medal_interests;
create policy "interesse criar" on public.medal_interests for insert to authenticated
  with check (
    user_id = auth.uid()
    and (select count(*) from public.circuit_stages s where s.circuit_id = medal_interests.circuit_id) > 0
    and (select count(*) from public.circuit_stages s where s.circuit_id = medal_interests.circuit_id)
      = (select count(distinct c.stage_id) from public.claims c
         where c.user_id = auth.uid() and c.circuit_id = medal_interests.circuit_id and c.status = 'aprovado')
  );

-- reportes: qualquer pessoa com conta reporta; só o admin lê
drop policy if exists "reportes criar" on public.reports;
create policy "reportes criar" on public.reports for insert to authenticated
  with check (reporter_id = auth.uid());
drop policy if exists "reportes ler" on public.reports;
create policy "reportes ler" on public.reports for select to authenticated
  using (public.is_admin());

-- =====================================================================
-- ESTANTE: provas registadas pelo atleta (estejam ou não num circuito)
-- =====================================================================
create table if not exists public.races (
  id              uuid primary key default gen_random_uuid(),
  user_id         uuid not null references public.profiles(id) on delete cascade,
  sport           text not null check (sport in ('estrada','trail','triatlo','duatlo','ciclismo')),
  race_name       text not null check (char_length(race_name) between 3 and 160),
  race_date       date not null check (race_date <= current_date),
  race_location   text check (race_location is null or char_length(race_location) <= 120),
  distance_km     numeric(7,3) not null check (distance_km > 0 and distance_km < 400),
  finish_time     text check (finish_time is null or finish_time ~ '^\d{1,2}:\d{2}(:\d{2})?$'),
  -- verificação (opcional)
  bib             text check (bib is null or char_length(bib) between 1 and 20),
  name_on_results text check (name_on_results is null or char_length(name_on_results) between 3 and 120),
  results_url     text check (results_url is null or (results_url ~* '^https://' and char_length(results_url) <= 1000)),
  verify_status   text not null default 'nenhum' check (verify_status in ('nenhum','pendente','aprovado','rejeitado')),
  official_time   text, position int, category text, admin_note text,
  reviewed_at     timestamptz, reviewed_by uuid references public.profiles(id),
  created_at      timestamptz not null default now()
);
create unique index if not exists races_unique_bib
  on public.races (lower(trim(race_name)), race_date, lower(trim(bib)))
  where verify_status in ('pendente','aprovado');

alter table public.races enable row level security;

drop policy if exists "estante ler" on public.races;
create policy "estante ler" on public.races for select to authenticated
  using (user_id = auth.uid() or public.is_admin());

drop policy if exists "estante criar" on public.races;
create policy "estante criar" on public.races for insert to authenticated
  with check (
    user_id = auth.uid()
    and verify_status in ('nenhum','pendente')
    and official_time is null and position is null and category is null
    and admin_note is null and reviewed_at is null and reviewed_by is null
    and (verify_status = 'nenhum' or (bib is not null and name_on_results is not null and results_url is not null))
  );

drop policy if exists "estante apagar" on public.races;
create policy "estante apagar" on public.races for delete to authenticated
  using (user_id = auth.uid());

drop policy if exists "estante validar" on public.races;
create policy "estante validar" on public.races for update to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- o atleta pede verificação de uma prova que já está na estante
create or replace function public.request_race_verification(p_id uuid, p_bib text, p_name text, p_url text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if coalesce(p_url,'') !~* '^https://' or coalesce(trim(p_bib),'') = '' or char_length(coalesce(trim(p_name),'')) < 3 then
    raise exception 'dados_em_falta';
  end if;
  update public.races
     set bib = trim(p_bib), name_on_results = trim(p_name), results_url = trim(p_url),
         verify_status = 'pendente', admin_note = null
   where id = p_id and user_id = auth.uid() and verify_status in ('nenhum','rejeitado');
  if not found then raise exception 'nao_permitido'; end if;
end $$;
revoke all on function public.request_race_verification(uuid,text,text,text) from public, anon;
grant execute on function public.request_race_verification(uuid,text,text,text) to authenticated;

-- Privacidade: o nome só pode ser alterado pelo administrador; o atleta só muda a visibilidade
revoke update on public.profiles from anon, authenticated;
grant update (visibility) on public.profiles to authenticated;
drop policy if exists "perfil visibilidade" on public.profiles;
create policy "perfil visibilidade" on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- Quem pode ver a estante de alguém ("amigos" ainda não está ativo e conta como privado)
create or replace function public.can_view(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_user = auth.uid()
      or public.is_admin()
      or exists (select 1 from public.profiles where id = p_user and visibility = 'publico')
$$;
grant execute on function public.can_view(uuid) to anon, authenticated;

-- Cartão público do perfil: só nome e visibilidade (nunca o email)
create or replace view public.profile_cards as
  select id, full_name, visibility from public.profiles where public.can_view(id);

-- A estante: provas registadas + provas validadas em circuitos.
-- Só colunas seguras: nunca dorsal, links de classificação nem notas internas.
create or replace view public.shelf as
  select r.id, r.user_id, 'prova'::text as source, r.sport, r.race_name, r.race_date, r.race_location,
         r.distance_km, coalesce(r.official_time, r.finish_time) as finish_time, r.position, r.category,
         (r.verify_status = 'aprovado') as verified, r.verify_status,
         case when r.user_id = auth.uid() then r.admin_note end as admin_note,
         null::text as circuit_id, null::text as stage_id, r.created_at
    from public.races r
   where public.can_view(r.user_id)
  union all
  select c.id, c.user_id, 'circuito', ci.sport, c.race_name, c.race_date, c.race_location,
         c.distance_km, c.official_time, c.position, c.category,
         true, 'aprovado', null, c.circuit_id, c.stage_id, c.created_at
    from public.claims c join public.circuits ci on ci.id = c.circuit_id
   where c.status = 'aprovado' and public.can_view(c.user_id);

grant select on public.profile_cards, public.shelf to anon, authenticated;

-- =====================================================================
-- NOTIFICAÇÕES (sininho): criadas automaticamente pela base de dados
-- =====================================================================
create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles(id) on delete cascade,
  kind       text not null,          -- prova_aprovada, prova_rejeitada, etapa_aprovada, etapa_rejeitada, circuito_completo, parabens, ...
  title      text not null,
  body       text,
  link       text,                   -- página da app a abrir (ex.: #/eu)
  ref_id     text,                   -- prova, pedido ou circuito a que se refere
  read_at    timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications (user_id, created_at desc);
alter table public.notifications enable row level security;

drop policy if exists "notificacoes ler" on public.notifications;
create policy "notificacoes ler" on public.notifications for select to authenticated
  using (user_id = auth.uid());
drop policy if exists "notificacoes marcar lidas" on public.notifications;
create policy "notificacoes marcar lidas" on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
-- o atleta só pode marcar como lida; ninguém cria notificações pela app (só os gatilhos abaixo)
revoke insert, update, delete on public.notifications from anon, authenticated;
grant update (read_at) on public.notifications to authenticated;

create or replace function public.fmt_date(d date) returns text language sql immutable as $$
  select to_char(d, 'DD/MM/YYYY')
$$;

-- Prova da estante aprovada ou rejeitada
create or replace function public.notify_race_review()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.verify_status is distinct from old.verify_status then
    if new.verify_status = 'aprovado' then
      insert into public.notifications (user_id, kind, title, body, link, ref_id)
      values (new.user_id, 'prova_aprovada', 'Prova verificada',
              new.race_name || ' (' || fmt_date(new.race_date) || ') já tem o selo de verificada.', '#/eu', new.id::text);
    elsif new.verify_status = 'rejeitado' then
      insert into public.notifications (user_id, kind, title, body, link, ref_id)
      values (new.user_id, 'prova_rejeitada', 'Prova não verificada',
              new.race_name || ': ' || coalesce(new.admin_note, 'não foi possível confirmar na classificação.'), '#/eu', new.id::text);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists races_notify on public.races;
create trigger races_notify after update on public.races
  for each row execute function public.notify_race_review();

-- Etapa de circuito aprovada ou rejeitada (+ circuito completo)
create or replace function public.notify_claim_review()
returns trigger language plpgsql security definer set search_path = public as $$
declare c_name text; s_label text; n_stages int; n_done int;
begin
  if new.status is distinct from old.status then
    select name into c_name from public.circuits where id = new.circuit_id;
    select label into s_label from public.circuit_stages where id = new.stage_id;
    if new.status = 'aprovado' then
      insert into public.notifications (user_id, kind, title, body, link, ref_id)
      values (new.user_id, 'etapa_aprovada', 'Etapa validada',
              new.race_name || ' conta para o circuito ' || c_name || ' (' || s_label || ').', '#/c/' || new.circuit_id, new.id::text);
      select count(*) into n_stages from public.circuit_stages where circuit_id = new.circuit_id;
      select count(distinct stage_id) into n_done from public.claims
       where user_id = new.user_id and circuit_id = new.circuit_id and status = 'aprovado';
      if n_stages > 0 and n_done = n_stages and not exists (
           select 1 from public.notifications
            where user_id = new.user_id and kind = 'circuito_completo' and ref_id = new.circuit_id) then
        insert into public.notifications (user_id, kind, title, body, link, ref_id)
        values (new.user_id, 'circuito_completo', 'Circuito completo!',
                'Completaste o circuito ' || c_name || '. A medalha já está na tua estante.', '#/c/' || new.circuit_id, new.circuit_id);
      end if;
    elsif new.status = 'rejeitado' then
      insert into public.notifications (user_id, kind, title, body, link, ref_id)
      values (new.user_id, 'etapa_rejeitada', 'Etapa rejeitada',
              new.race_name || ' (' || c_name || '): ' || coalesce(new.admin_note, 'não foi possível confirmar na classificação.'),
              '#/c/' || new.circuit_id, new.id::text);
    end if;
  end if;
  return new;
end $$;
drop trigger if exists claims_notify on public.claims;
create trigger claims_notify after update on public.claims
  for each row execute function public.notify_claim_review();

-- =====================================================================
-- Circuitos de EXEMPLO (os circuitos reais ainda não estão definidos)
-- =====================================================================
insert into public.circuits (id, name, type, sport, description, is_example, sort) values
 ('5-meias', '5 Meias', 'nacional', 'estrada',
  'Cinco meias maratonas oficiais diferentes, em qualquer ponto do país, ao teu ritmo.', true, 1),
 ('10k-do-norte', '10K do Norte', 'regional', 'estrada',
  'Três 10K oficiais diferentes nos distritos de Viana do Castelo, Braga, Porto, Vila Real ou Bragança.', true, 2),
 ('trilho-crescente', 'Trilho Crescente', 'superacao', 'trail',
  'Sobe de distância no trail: um curto, um médio e um longo, em qualquer prova oficial de trail em Portugal.', true, 3),
 ('triatlo-do-norte', 'Triatlo do Norte', 'regional', 'triatlo',
  'Três triatlos oficiais diferentes no Norte, em qualquer distância (super sprint, sprint, olímpico ou mais).', true, 4)
on conflict (id) do nothing;

insert into public.circuit_stages (id, circuit_id, position, label, min_km, max_km, rule) values
 ('5-meias-1', '5-meias', 1, '1.ª meia maratona', 21, null, 'Qualquer meia maratona oficial em Portugal'),
 ('5-meias-2', '5-meias', 2, '2.ª meia maratona', 21, null, 'Qualquer meia maratona oficial em Portugal'),
 ('5-meias-3', '5-meias', 3, '3.ª meia maratona', 21, null, 'Qualquer meia maratona oficial em Portugal'),
 ('5-meias-4', '5-meias', 4, '4.ª meia maratona', 21, null, 'Qualquer meia maratona oficial em Portugal'),
 ('5-meias-5', '5-meias', 5, '5.ª meia maratona', 21, null, 'Qualquer meia maratona oficial em Portugal'),
 ('10k-do-norte-1', '10k-do-norte', 1, '1.ª 10K', 10, null, 'Qualquer 10K oficial no Norte'),
 ('10k-do-norte-2', '10k-do-norte', 2, '2.ª 10K', 10, null, 'Qualquer 10K oficial no Norte'),
 ('10k-do-norte-3', '10k-do-norte', 3, '3.ª 10K', 10, null, 'Qualquer 10K oficial no Norte'),
 ('trilho-crescente-1', 'trilho-crescente', 1, 'Trail curto', null, 10,    'Trail oficial até 10 km'),
 ('trilho-crescente-2', 'trilho-crescente', 2, 'Trail médio', 10.01, 25,  'Trail oficial com mais de 10 e até 25 km'),
 ('trilho-crescente-3', 'trilho-crescente', 3, 'Trail longo', 25.01, 45,  'Trail oficial com mais de 25 e até 45 km'),
 ('triatlo-do-norte-1', 'triatlo-do-norte', 1, '1.º triatlo', null, null, 'Qualquer triatlo oficial no Norte'),
 ('triatlo-do-norte-2', 'triatlo-do-norte', 2, '2.º triatlo', null, null, 'Qualquer triatlo oficial no Norte'),
 ('triatlo-do-norte-3', 'triatlo-do-norte', 3, '3.º triatlo', null, null, 'Qualquer triatlo oficial no Norte')
on conflict (id) do nothing;

-- =====================================================================
-- DEPOIS de criares a tua conta na app, torna-te administrador:
--   update public.profiles set is_admin = true where email = 'o-teu@email.pt';
-- =====================================================================
