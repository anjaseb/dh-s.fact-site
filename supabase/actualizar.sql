-- Correr UMA vez no SQL Editor do Supabase, depois do instalar.sql.
-- estado_licenca passa a volatile: o limite de pedidos grava antes de cada chamada.
alter function public.estado_licenca(text) volatile;
notify pgrst, 'reload schema';


alter table public.pedido add column if not exists email text check (length(email) between 5 and 120);

create or replace function public.enviar_pedido(p_nif text, p_plano text, p_referencia text, p_email text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_email is null or trim(p_email) !~ '^[^@\s?&]+@[^@\s?&]+\.[^@\s?&]+$' then
    raise exception 'Email inválido.';
  end if;
  insert into public.pedido (nif, plano, referencia, email)
  values (upper(trim(p_nif)), p_plano, upper(trim(p_referencia)), lower(trim(p_email)))
  on conflict (nif, referencia) do nothing;
end $$;
revoke all on function public.enviar_pedido(text, text, text, text) from public;
grant execute on function public.enviar_pedido(text, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

-- Contas empresariais, suspensão com aviso prévio e registo das acções do produtor.
create table public.conta (
  nif text not null check (nif ~ '^[0-9A-Z]{9,14}$'),
  id text not null check (length(id) between 16 and 64),
  nome text not null,
  email text,
  telefone text,
  morada text,
  versao text,
  primeiro_em timestamptz not null default now(),
  visto_em timestamptz not null default now(),
  primary key (nif, id)
);
create table public.suspensao (
  nif text primary key,
  bloqueia_em date not null,
  motivo text not null,
  criada_em timestamptz not null default now()
);
create table public.registo_admin (
  id bigint generated always as identity primary key,
  nif text not null,
  accao text not null,
  motivo text,
  user_id uuid not null,
  quando timestamptz not null default now()
);
alter table public.conta enable row level security;
alter table public.suspensao enable row level security;
alter table public.registo_admin enable row level security;
revoke all on public.conta, public.suspensao, public.registo_admin from anon, authenticated;
grant select on public.conta, public.suspensao, public.registo_admin to authenticated;
create policy ler on public.conta for select to authenticated
  using (exists (select 1 from public.produtor where user_id = (select auth.uid())));
create policy ler on public.suspensao for select to authenticated
  using (exists (select 1 from public.produtor where user_id = (select auth.uid())));
create policy ler on public.registo_admin for select to authenticated
  using (exists (select 1 from public.produtor where user_id = (select auth.uid())));

-- O programa regista-se e recebe a data de suspensão (ou nulo). O motivo não é devolvido.
create function public.registar_conta(p_nif text, p_id text, p_nome text, p_email text, p_telefone text, p_morada text, p_versao text)
returns date language plpgsql security definer set search_path = '' as $$
declare v_nif text := upper(trim(p_nif));
begin
  insert into public.conta (nif, id, nome, email, telefone, morada, versao)
  values (v_nif, p_id, left(p_nome, 120), left(p_email, 120), left(p_telefone, 40), left(p_morada, 200), left(p_versao, 20))
  on conflict (nif, id) do update set nome = excluded.nome, email = excluded.email, telefone = excluded.telefone,
    morada = excluded.morada, versao = excluded.versao, visto_em = now();
  return (select bloqueia_em from public.suspensao where nif = v_nif);
end $$;

create function public.suspender_conta(p_nif text, p_motivo text, p_dias int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  if p_dias is null or p_dias not between 1 and 60 or coalesce(trim(p_motivo), '') = '' then
    raise exception 'Indique o motivo e de 1 a 60 dias de aviso.';
  end if;
  insert into public.suspensao (nif, bloqueia_em, motivo) values (upper(trim(p_nif)), current_date + p_dias, trim(p_motivo))
    on conflict (nif) do update set bloqueia_em = excluded.bloqueia_em, motivo = excluded.motivo, criada_em = now();
  insert into public.registo_admin (nif, accao, motivo, user_id) values (upper(trim(p_nif)), 'suspender', trim(p_motivo), auth.uid());
end $$;

create function public.reactivar_conta(p_nif text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  delete from public.suspensao where nif = upper(trim(p_nif));
  insert into public.registo_admin (nif, accao, user_id) values (upper(trim(p_nif)), 'reactivar', auth.uid());
end $$;

revoke all on function public.registar_conta(text, text, text, text, text, text, text) from public;
grant execute on function public.registar_conta(text, text, text, text, text, text, text) to anon, authenticated;
revoke all on function public.suspender_conta(text, text, int), public.reactivar_conta(text) from public, anon;
grant execute on function public.suspender_conta(text, text, int), public.reactivar_conta(text) to authenticated;

-- O registo de contas também tem limite por IP.
create or replace function public.limitar_pedido() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_cab json := nullif(current_setting('request.headers', true), '')::json;
  v_metodo text := current_setting('request.method', true);
  v_caminho text := current_setting('request.path', true);
  v_papel text := coalesce(nullif(current_setting('request.jwt.claims', true), '')::json ->> 'role', 'anon');
  v_ip text;
  v_funcao text;
  v_max int;
begin
  if v_metodo is distinct from 'POST' or v_papel <> 'anon' then
    return;
  end if;
  v_funcao := substring(v_caminho from 'rpc/([a-z_]+)');
  -- Limites por hora e por IP, folgados porque várias lojas podem partilhar o mesmo endereço.
  v_max := case v_funcao
    when 'enviar_pedido' then 10
    when 'substituir_computador' then 20
    when 'estado_licenca' then 200
    when 'registar_conta' then 200
    when 'activar_computador' then 200
    when 'sincronizar' then 3000
    when 'sincronizar_gestao' then 3000
  end;
  if v_max is null then
    return;
  end if;
  v_ip := coalesce(v_cab ->> 'cf-connecting-ip', split_part(v_cab ->> 'x-forwarded-for', ',', 1), '?');
  if not public.contar_pedido(v_funcao || ':' || v_ip, v_max) then
    raise sqlstate 'PT429' using message = 'Demasiados pedidos. Tente mais tarde.';
  end if;
end $$;
notify pgrst, 'reload schema';


-- Preços dos planos (em cêntimos).
update public.plano set preco_cent = 10000000 where codigo = 'anual';
update public.plano set preco_cent = 5000000 where codigo = 'semestral';
notify pgrst, 'reload schema';
