-- DH s.fact: instalação completa. Correr UMA vez, num projecto Supabase NOVO.
begin;

-- ===== 0001_esquema.sql =====
-- Passo 10.1: cópia online, só de leitura, dos dados do DH s.fact.
-- Não guarda senhas, chaves, assinaturas (JWS) nem preços de custo. Valores em cêntimos.
create table public.empresa (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  nif text not null unique,
  actualizado_em timestamptz -- última sincronização
);
-- Quem pode ver cada empresa.
create table public.membro (
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.empresa(id) on delete cascade,
  primary key (user_id, empresa_id)
);
create table public.documento (
  empresa_id uuid not null references public.empresa(id) on delete cascade,
  documento_no text not null,
  tipo text not null check (tipo in ('FT','FR','FA','NC')),
  estabelecimento text not null,
  data_documento date not null,
  cliente_nome text not null,
  cliente_nif text not null,
  total_sem_iva_cent bigint not null,
  total_iva_cent bigint not null,
  total_cent bigint not null,
  em_aberto_cent bigint not null default 0,
  referencia_no text, -- nas notas de crédito, a factura de origem
  primary key (empresa_id, documento_no)
);
create index on public.documento (empresa_id, data_documento desc);
create table public.recibo (
  empresa_id uuid not null references public.empresa(id) on delete cascade,
  documento_no text not null,
  data_documento date not null,
  cliente_nome text not null,
  total_cent bigint not null,
  forma_pagamento text not null,
  primary key (empresa_id, documento_no)
);
create table public.artigo (
  empresa_id uuid not null references public.empresa(id) on delete cascade,
  codigo text not null,
  descricao text not null,
  tipo text not null check (tipo in ('produto','servico')),
  preco_cent bigint not null,
  stock_milesimos bigint not null default 0,
  stock_minimo_milesimos bigint not null default 0,
  activo boolean not null default true,
  primary key (empresa_id, codigo)
);

-- Segurança: cada utilizador só lê as suas empresas e não escreve nada.
alter table public.empresa enable row level security;
alter table public.membro enable row level security;
alter table public.documento enable row level security;
alter table public.recibo enable row level security;
alter table public.artigo enable row level security;

revoke all on public.empresa, public.membro, public.documento, public.recibo, public.artigo from anon, authenticated;
grant select on public.empresa, public.membro, public.documento, public.recibo, public.artigo to authenticated;

create policy ler on public.membro for select to authenticated
  using (user_id = (select auth.uid()));
create policy ler on public.empresa for select to authenticated
  using (id in (select empresa_id from public.membro where user_id = (select auth.uid())));
create policy ler on public.documento for select to authenticated
  using (empresa_id in (select empresa_id from public.membro where user_id = (select auth.uid())));
create policy ler on public.recibo for select to authenticated
  using (empresa_id in (select empresa_id from public.membro where user_id = (select auth.uid())));
create policy ler on public.artigo for select to authenticated
  using (empresa_id in (select empresa_id from public.membro where user_id = (select auth.uid())));


-- ===== 0002_sincronizar.sql =====
-- Passo 10.2: o programa envia os dados por esta função, com a chave da empresa.
-- A tabela das chaves guarda só o resumo (SHA-256) e ninguém a lê pela API.
create table public.chave_sync (
  empresa_id uuid primary key references public.empresa(id) on delete cascade,
  resumo bytea not null unique
);
alter table public.chave_sync enable row level security;
revoke all on public.chave_sync from anon, authenticated;

-- Só para o SQL Editor: cria a empresa (ou troca a chave) e mostra a chave uma única vez.
create function public.criar_empresa(p_nome text, p_nif text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_chave text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  insert into public.empresa (nome, nif) values (p_nome, p_nif)
  on conflict (nif) do update set nome = excluded.nome
  returning id into v_id;
  insert into public.chave_sync values (v_id, sha256(convert_to(v_chave, 'UTF8')))
  on conflict (empresa_id) do update set resumo = excluded.resumo;
  return v_chave;
end $$;
revoke all on function public.criar_empresa(text, text) from public, anon, authenticated;

-- Pode repetir-se o mesmo envio sem duplicar nada. Se algo falhar, nada é gravado.
create function public.sincronizar(p_chave text, p_dados jsonb) returns timestamptz
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_agora timestamptz := now();
begin
  select empresa_id into v_id from public.chave_sync
   where resumo = sha256(convert_to(p_chave, 'UTF8'));
  if v_id is null then
    raise exception 'Chave de sincronização inválida.' using errcode = '28000';
  end if;
  if coalesce(jsonb_array_length(p_dados->'documentos'), 0) > 500
     or coalesce(jsonb_array_length(p_dados->'recibos'), 0) > 500
     or coalesce(jsonb_array_length(p_dados->'artigos'), 0) > 500 then
    raise exception 'No máximo 500 registos de cada tipo por envio.';
  end if;

  insert into public.documento
  select v_id, x.documento_no, x.tipo, x.estabelecimento, x.data_documento, x.cliente_nome, x.cliente_nif,
         x.total_sem_iva_cent, x.total_iva_cent, x.total_cent, x.em_aberto_cent, x.referencia_no
    from jsonb_populate_recordset(null::public.documento, coalesce(p_dados->'documentos', '[]')) x
  on conflict (empresa_id, documento_no) do update
    set em_aberto_cent = excluded.em_aberto_cent; -- o resto do documento não muda depois de emitido

  insert into public.recibo
  select v_id, x.documento_no, x.data_documento, x.cliente_nome, x.total_cent, x.forma_pagamento
    from jsonb_populate_recordset(null::public.recibo, coalesce(p_dados->'recibos', '[]')) x
  on conflict (empresa_id, documento_no) do nothing;

  insert into public.artigo
  select v_id, x.codigo, x.descricao, x.tipo, x.preco_cent, x.stock_milesimos, x.stock_minimo_milesimos, x.activo
    from jsonb_populate_recordset(null::public.artigo, coalesce(p_dados->'artigos', '[]')) x
  on conflict (empresa_id, codigo) do update set
    descricao = excluded.descricao, tipo = excluded.tipo, preco_cent = excluded.preco_cent,
    stock_milesimos = excluded.stock_milesimos,
    stock_minimo_milesimos = excluded.stock_minimo_milesimos, activo = excluded.activo;

  update public.empresa set actualizado_em = v_agora where id = v_id;
  return v_agora;
end $$;
revoke all on function public.sincronizar(text, jsonb) from public;
grant execute on function public.sincronizar(text, jsonb) to anon;


-- ===== 0003_resumos.sql =====
-- Passo 10.3: resumos para a página web. security_invoker: valem as permissões de quem consulta.
-- Vendas do dia: FT, FR e FA, menos as notas de crédito.
create view public.vendas_por_dia with (security_invoker = true) as
select empresa_id, data_documento,
       sum(case when tipo = 'NC' then -total_sem_iva_cent else total_sem_iva_cent end)::bigint as sem_iva_cent,
       sum(case when tipo = 'NC' then -total_iva_cent else total_iva_cent end)::bigint as iva_cent,
       sum(case when tipo = 'NC' then -total_cent else total_cent end)::bigint as total_cent,
       count(*) filter (where tipo <> 'NC') as documentos
  from public.documento
 group by empresa_id, data_documento;

create view public.por_receber with (security_invoker = true) as
select empresa_id, documento_no, data_documento, cliente_nome, total_cent, em_aberto_cent
  from public.documento
 where tipo in ('FT', 'FA') and em_aberto_cent > 0;

-- A mesma regra do programa.
create view public.stock_em_falta with (security_invoker = true) as
select empresa_id, codigo, descricao, stock_milesimos, stock_minimo_milesimos
  from public.artigo
 where activo and tipo = 'produto'
   and stock_minimo_milesimos > 0 and stock_milesimos <= stock_minimo_milesimos;

revoke all on public.vendas_por_dia, public.por_receber, public.stock_em_falta from anon, authenticated;
grant select on public.vendas_por_dia, public.por_receber, public.stock_em_falta to authenticated;


-- ===== 0004_gestao.sql =====
-- Caixa, compras, contas a pagar e lucro: uma fotografia por empresa, substituída em cada envio
-- (assim, o que for anulado no programa também desaparece na web).
create table public.gestao (
  empresa_id uuid primary key references public.empresa(id) on delete cascade,
  dados jsonb not null
);
alter table public.gestao enable row level security;
revoke all on public.gestao from anon, authenticated;
grant select on public.gestao to authenticated;
create policy ler on public.gestao for select to authenticated
  using (empresa_id in (select empresa_id from public.membro where user_id = (select auth.uid())));

create function public.sincronizar_gestao(p_chave text, p_dados jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  select empresa_id into v_id from public.chave_sync
   where resumo = sha256(convert_to(p_chave, 'UTF8'));
  if v_id is null then
    raise exception 'Chave de sincronização inválida.' using errcode = '28000';
  end if;
  insert into public.gestao values (v_id, p_dados)
  on conflict (empresa_id) do update set dados = excluded.dados;
end $$;
revoke all on function public.sincronizar_gestao(text, jsonb) from public;
grant execute on function public.sincronizar_gestao(text, jsonb) to anon;


-- ===== 0005_so_admin.sql =====
-- A consulta web é só para administradores. Contas novas não vêem nada até serem marcadas.
alter table public.membro add column admin boolean not null default false;
-- As outras políticas lêem a tabela membro, por isso herdam esta restrição.
drop policy ler on public.membro;
create policy ler on public.membro for select to authenticated
  using (user_id = (select auth.uid()) and admin);


-- ===== 0006_planos.sql =====
-- Passo 3: planos, pedidos (NIF + referência da transferência) e licenças.

create table public.plano (
  codigo text primary key,
  nome text not null,
  meses int not null check (meses > 0),
  preco_cent bigint check (preco_cent > 0) -- por definir
);
insert into public.plano (codigo, nome, meses) values
  ('semestral', 'Plano de 6 meses', 6),
  ('anual', 'Plano anual', 12);

-- Quem pode ver pedidos e conceder planos (o produtor do programa).
create table public.produtor (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create table public.pedido (
  id uuid primary key default gen_random_uuid(),
  nif text not null check (nif ~ '^[0-9A-Z]{9,14}$'),
  plano text not null references public.plano(codigo),
  referencia text not null check (length(referencia) between 4 and 60),
  estado text not null default 'pendente' check (estado in ('pendente', 'concedido')),
  criado_em timestamptz not null default now(),
  unique (nif, referencia)
);

create table public.licenca (
  numero_activacao text primary key,
  pedido_id uuid not null unique references public.pedido(id),
  nif text not null,
  plano text not null references public.plano(codigo),
  inicio date not null,
  fim date not null
);
create index on public.licenca (nif, fim desc);

alter table public.plano enable row level security;
alter table public.produtor enable row level security;
alter table public.pedido enable row level security;
alter table public.licenca enable row level security;
revoke all on public.plano, public.produtor, public.pedido, public.licenca from anon, authenticated;
grant select on public.plano to anon, authenticated;
grant select on public.produtor, public.pedido, public.licenca to authenticated;

create policy ler on public.plano for select to anon, authenticated using (true);
create policy ler on public.produtor for select to authenticated
  using (user_id = (select auth.uid()));
create policy ler on public.pedido for select to authenticated
  using (exists (select 1 from public.produtor where user_id = (select auth.uid())));
create policy ler on public.licenca for select to authenticated
  using (exists (select 1 from public.produtor where user_id = (select auth.uid())));

-- O cliente envia o NIF, o plano e a referência. Não activa nada.
create function public.enviar_pedido(p_nif text, p_plano text, p_referencia text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.pedido (nif, plano, referencia)
  values (upper(trim(p_nif)), p_plano, upper(trim(p_referencia)))
  on conflict (nif, referencia) do nothing;
end $$;
revoke all on function public.enviar_pedido(text, text, text) from public;
grant execute on function public.enviar_pedido(text, text, text) to anon, authenticated;

-- O produtor confirma o pagamento no banco e concede o plano. Devolve o número de activação.
create function public.conceder_plano(p_pedido uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v public.pedido;
  v_meses int;
  v_inicio date;
  v_numero text;
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  select * into v from public.pedido where id = p_pedido and estado = 'pendente' for update;
  if not found then
    raise exception 'Pedido inexistente ou já concedido.';
  end if;
  select meses into v_meses from public.plano where codigo = v.plano;
  -- Uma renovação antecipada começa quando acaba o plano em curso.
  select greatest(current_date, coalesce(max(fim), current_date)) into v_inicio
    from public.licenca where nif = v.nif;
  v_numero := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
  insert into public.licenca values
    (v_numero, v.id, v.nif, v.plano, v_inicio, (v_inicio + make_interval(months => v_meses))::date);
  update public.pedido set estado = 'concedido' where id = v.id;
  return v_numero;
end $$;
revoke all on function public.conceder_plano(uuid) from public, anon;
grant execute on function public.conceder_plano(uuid) to authenticated;


-- ===== 0007_estado_licenca.sql =====
-- Passo 6: o programa consulta, pelo NIF, o plano em vigor.
create function public.estado_licenca(p_nif text) returns table (numero_activacao text, plano text, fim date)
language sql stable security definer set search_path = '' as $$
  select l.numero_activacao, l.plano,
         (select max(f.fim) from public.licenca f where f.nif = l.nif)
  from public.licenca l
  where l.nif = upper(trim(p_nif)) and l.inicio <= current_date and l.fim > current_date
  order by l.inicio desc limit 1
$$;
revoke all on function public.estado_licenca(text) from public;
grant execute on function public.estado_licenca(text) to anon, authenticated;


-- ===== 0008_limite_consulta.sql =====
-- Plano grátis: a consulta online dos dados só abre com um plano pago em vigor.
-- Os dados continuam a ser recebidos; voltam a aparecer quando a empresa paga.
create function public.empresa_paga(p_empresa uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.empresa e join public.licenca l on l.nif = upper(trim(e.nif))
   where e.id = p_empresa and l.inicio <= current_date and l.fim > current_date)
$$;
revoke all on function public.empresa_paga(uuid) from public;
grant execute on function public.empresa_paga(uuid) to authenticated;

-- "restrictive": soma-se às permissões que já existem, não as substitui.
create policy plano_pago on public.documento as restrictive for select to authenticated
  using (public.empresa_paga(empresa_id));
create policy plano_pago on public.recibo as restrictive for select to authenticated
  using (public.empresa_paga(empresa_id));
create policy plano_pago on public.artigo as restrictive for select to authenticated
  using (public.empresa_paga(empresa_id));
create policy plano_pago on public.gestao as restrictive for select to authenticated
  using (public.empresa_paga(empresa_id));


-- ===== 0009_anular.sql =====
-- Anular um plano concedido por engano. A linha fica guardada, com o motivo.
alter table public.licenca add column anulada_em timestamptz, add column motivo_anulacao text;
alter table public.pedido drop constraint pedido_estado_check;
alter table public.pedido add constraint pedido_estado_check
  check (estado in ('pendente', 'concedido', 'anulado'));

create function public.anular_plano(p_numero text, p_motivo text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_pedido uuid;
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then
    raise exception 'Indique o motivo.';
  end if;
  update public.licenca set anulada_em = now(), motivo_anulacao = left(trim(p_motivo), 200)
    where numero_activacao = p_numero and anulada_em is null
    returning pedido_id into v_pedido;
  if v_pedido is null then
    raise exception 'Plano inexistente ou já anulado.';
  end if;
  update public.pedido set estado = 'anulado' where id = v_pedido;
end $$;
revoke all on function public.anular_plano(text, text) from public, anon;
grant execute on function public.anular_plano(text, text) to authenticated;

-- Os planos anulados deixam de contar.
create or replace function public.estado_licenca(p_nif text) returns table (numero_activacao text, plano text, fim date)
language sql stable security definer set search_path = '' as $$
  select l.numero_activacao, l.plano,
         (select max(f.fim) from public.licenca f where f.nif = l.nif and f.anulada_em is null)
  from public.licenca l
  where l.nif = upper(trim(p_nif)) and l.anulada_em is null
    and l.inicio <= current_date and l.fim > current_date
  order by l.inicio desc limit 1
$$;

create or replace function public.empresa_paga(p_empresa uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.empresa e join public.licenca l on l.nif = upper(trim(e.nif))
   where e.id = p_empresa and l.anulada_em is null
     and l.inicio <= current_date and l.fim > current_date)
$$;

create or replace function public.conceder_plano(p_pedido uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v public.pedido;
  v_meses int;
  v_inicio date;
  v_numero text;
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  select * into v from public.pedido where id = p_pedido and estado = 'pendente' for update;
  if not found then
    raise exception 'Pedido inexistente ou já concedido.';
  end if;
  select meses into v_meses from public.plano where codigo = v.plano;
  select greatest(current_date, coalesce(max(fim), current_date)) into v_inicio
    from public.licenca where nif = v.nif and anulada_em is null;
  v_numero := upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
  insert into public.licenca (numero_activacao, pedido_id, nif, plano, inicio, fim)
  values (v_numero, v.id, v.nif, v.plano, v_inicio, (v_inicio + make_interval(months => v_meses))::date);
  update public.pedido set estado = 'concedido' where id = v.id;
  return v_numero;
end $$;


-- ===== 0010_computadores.sql =====
-- Limite de computadores por plano: grátis 1, 6 meses 6, anual 10.
alter table public.plano add column max_computadores int not null default 1 check (max_computadores > 0);
update public.plano set max_computadores = 6, nome = 'Plano de 6 meses (até 6 computadores)' where codigo = 'semestral';
update public.plano set max_computadores = 10, nome = 'Plano anual (até 10 computadores)' where codigo = 'anual';

create table public.computador (
  nif text not null check (nif ~ '^[0-9A-Z]{9,14}$'),
  id text not null check (length(id) between 16 and 64),
  registado_em timestamptz not null default clock_timestamp(),
  primary key (nif, id)
);
alter table public.computador enable row level security;
revoke all on public.computador from anon, authenticated;

-- Regista o computador se couber e diz se pode emitir. Os primeiros registados têm prioridade,
-- para o limite também valer quando um plano acaba.
create function public.activar_computador(p_nif text, p_id text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_nif text := upper(trim(p_nif));
  v_max int;
  v_desde timestamptz;
begin
  perform pg_advisory_xact_lock(hashtext(v_nif));
  select p.max_computadores into v_max
    from public.licenca l join public.plano p on p.codigo = l.plano
    where l.nif = v_nif and l.anulada_em is null and l.inicio <= current_date and l.fim > current_date
    order by l.inicio desc limit 1;
  v_max := coalesce(v_max, 1);
  select registado_em into v_desde from public.computador where nif = v_nif and id = p_id;
  if v_desde is null then
    if (select count(*) from public.computador where nif = v_nif) >= v_max then
      return false;
    end if;
    insert into public.computador (nif, id) values (v_nif, p_id);
    return true;
  end if;
  return (select count(*) from public.computador where nif = v_nif and registado_em < v_desde) < v_max;
end $$;
revoke all on function public.activar_computador(text, text) from public;
grant execute on function public.activar_computador(text, text) to anon, authenticated;

create function public.libertar_computadores(p_nif text) returns int
language plpgsql security definer set search_path = '' as $$
declare
  v_n int;
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  delete from public.computador where nif = upper(trim(p_nif));
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public.libertar_computadores(text) from public, anon;
grant execute on function public.libertar_computadores(text) to authenticated;


-- ===== 0011_codigo_activacao.sql =====
-- O número de activação passa a ser o código secreto: já não é dado a quem só sabe o NIF,
-- e é preciso para registar computadores num plano pago.
create or replace function public.estado_licenca(p_nif text) returns table (numero_activacao text, plano text, fim date)
language sql stable security definer set search_path = '' as $$
  select null::text, l.plano,
         (select max(f.fim) from public.licenca f where f.nif = l.nif and f.anulada_em is null)
  from public.licenca l
  where l.nif = upper(trim(p_nif)) and l.anulada_em is null
    and l.inicio <= current_date and l.fim > current_date
  order by l.inicio desc limit 1
$$;

alter table public.computador add column com_codigo boolean not null default false;

drop function public.activar_computador(text, text);
-- Devolve 'ok', 'limite' ou 'codigo' (falta o código ou está errado).
create function public.activar_computador(p_nif text, p_id text, p_codigo text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_nif text := upper(trim(p_nif));
  v_max int;
  v_pc public.computador;
  v_valido boolean;
begin
  perform pg_advisory_xact_lock(hashtext(v_nif));
  select p.max_computadores into v_max
    from public.licenca l join public.plano p on p.codigo = l.plano
    where l.nif = v_nif and l.anulada_em is null and l.inicio <= current_date and l.fim > current_date
    order by l.inicio desc limit 1;
  -- Serve o código de qualquer plano não anulado e não terminado deste NIF (incluindo renovações).
  v_valido := exists (select 1 from public.licenca where nif = v_nif and anulada_em is null
    and fim > current_date and numero_activacao = upper(trim(coalesce(p_codigo, ''))));
  select * into v_pc from public.computador where nif = v_nif and id = p_id;

  if v_max is not null then
    -- Plano pago: só contam os computadores registados com o código.
    if v_pc.com_codigo is not true then
      if not v_valido then
        return 'codigo';
      end if;
      if (select count(*) from public.computador where nif = v_nif and com_codigo) >= v_max then
        return 'limite';
      end if;
      insert into public.computador (nif, id, com_codigo) values (v_nif, p_id, true)
        on conflict (nif, id) do update set com_codigo = true;
      return 'ok';
    end if;
    return case when (select count(*) from public.computador
      where nif = v_nif and com_codigo and registado_em < v_pc.registado_em) < v_max then 'ok' else 'limite' end;
  end if;

  -- Plano grátis: um computador, com prioridade para quem já teve o código.
  if v_pc.id is null then
    if exists (select 1 from public.computador where nif = v_nif) then
      return 'limite';
    end if;
    insert into public.computador (nif, id) values (v_nif, p_id);
    return 'ok';
  end if;
  return case when exists (select 1 from public.computador c where c.nif = v_nif and c.id <> p_id
      and (c.com_codigo > v_pc.com_codigo or (c.com_codigo = v_pc.com_codigo and c.registado_em < v_pc.registado_em)))
    then 'limite' else 'ok' end;
end $$;
revoke all on function public.activar_computador(text, text, text) from public;
grant execute on function public.activar_computador(text, text, text) to anon, authenticated;


-- ===== 0012_trocas.sql =====
-- Troca de computadores pelo próprio cliente, com o código, até 2 por ano.
alter table public.computador add column visto_em timestamptz not null default now();

create table public.troca (nif text not null, feita_em timestamptz not null default now());
alter table public.troca enable row level security;
revoke all on public.troca from anon, authenticated;

create function public.substituir_computador(p_nif text, p_id text, p_codigo text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_nif text := upper(trim(p_nif));
  v_velho text;
begin
  perform pg_advisory_xact_lock(hashtext(v_nif));
  if not exists (select 1 from public.licenca where nif = v_nif and anulada_em is null
      and fim > current_date and numero_activacao = upper(trim(coalesce(p_codigo, '')))) then
    raise exception 'Código de activação errado.';
  end if;
  if (select count(*) from public.troca where nif = v_nif and feita_em > now() - interval '1 year') >= 2 then
    raise exception 'Já fez 2 trocas este ano. Contacte o produtor.';
  end if;
  select id into v_velho from public.computador where nif = v_nif and com_codigo and id <> p_id
    order by visto_em, registado_em limit 1;
  if v_velho is null then
    raise exception 'Não há outro computador para substituir.';
  end if;
  delete from public.computador where nif = v_nif and id = v_velho;
  insert into public.troca (nif) values (v_nif);
end $$;
revoke all on function public.substituir_computador(text, text, text) from public;
grant execute on function public.substituir_computador(text, text, text) to anon, authenticated;


-- ===== 0013_limite_pedidos.sql =====
-- Limite de pedidos anónimos por endereço IP.
-- Para desligar em caso de problema:
--   alter role authenticator reset pgrst.db_pre_request; notify pgrst, 'reload config';
create table public.contador (
  chave text not null,
  janela timestamptz not null,
  n int not null default 1,
  primary key (chave, janela)
);
alter table public.contador enable row level security;
revoke all on public.contador from anon, authenticated;

-- Conta um pedido na hora actual e diz se ainda está dentro do limite.
create function public.contar_pedido(p_chave text, p_max int) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_n int;
begin
  insert into public.contador as c (chave, janela) values (p_chave, date_trunc('hour', now()))
    on conflict (chave, janela) do update set n = c.n + 1
    returning n into v_n;
  if v_n = 1 then
    delete from public.contador where janela < now() - interval '1 day';
  end if;
  return v_n <= p_max;
end $$;
revoke all on function public.contar_pedido(text, int) from public, anon, authenticated;
grant execute on function public.contar_pedido(text, int) to service_role;

-- Corre antes de cada pedido à API. Só limita chamadas anónimas a funções.
create function public.limitar_pedido() returns void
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
grant execute on function public.limitar_pedido() to anon, authenticated, service_role;

alter role authenticator set pgrst.db_pre_request = 'public.limitar_pedido';
notify pgrst, 'reload config';


-- ===== 0014_correccoes_planos.sql =====
-- Correcções aos planos (correr depois de 0013).

-- 1. Quem pagou e ainda não escreveu o código não pode ficar sem facturar:
--    o primeiro computador continua a funcionar como no plano grátis.
create or replace function public.activar_computador(p_nif text, p_id text, p_codigo text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_nif text := upper(trim(p_nif));
  v_codigo text := upper(trim(coalesce(p_codigo, '')));
  v_max int;
  v_pc public.computador;
  v_valido boolean;
begin
  perform pg_advisory_xact_lock(hashtext(v_nif));
  select p.max_computadores into v_max
    from public.licenca l join public.plano p on p.codigo = l.plano
    where l.nif = v_nif and l.anulada_em is null and l.inicio <= current_date and l.fim > current_date
    order by l.inicio desc limit 1;
  v_valido := exists (select 1 from public.licenca where nif = v_nif and anulada_em is null
    and fim > current_date and numero_activacao = v_codigo);
  select * into v_pc from public.computador where nif = v_nif and id = p_id;

  if v_max is not null then
    if v_pc.com_codigo then
      return case when (select count(*) from public.computador
        where nif = v_nif and com_codigo and registado_em < v_pc.registado_em) < v_max then 'ok' else 'limite' end;
    end if;
    if v_valido then
      if (select count(*) from public.computador where nif = v_nif and com_codigo) >= v_max then
        return 'limite';
      end if;
      insert into public.computador (nif, id, com_codigo) values (v_nif, p_id, true)
        on conflict (nif, id) do update set com_codigo = true;
      return 'ok';
    end if;
    -- Código escrito mas errado.
    if v_codigo <> '' then
      return 'codigo';
    end if;
  end if;

  -- Regra do plano grátis: um computador, com prioridade para quem já teve o código.
  if v_pc.id is null then
    if exists (select 1 from public.computador where nif = v_nif) then
      return case when v_max is null then 'limite' else 'codigo' end;
    end if;
    insert into public.computador (nif, id) values (v_nif, p_id);
    return 'ok';
  end if;
  if exists (select 1 from public.computador c where c.nif = v_nif and c.id <> p_id
      and (c.com_codigo > v_pc.com_codigo or (c.com_codigo = v_pc.com_codigo and c.registado_em < v_pc.registado_em))) then
    return case when v_max is null then 'limite' else 'codigo' end;
  end if;
  return 'ok';
end $$;

-- 2. Anular um plano não pode deixar a renovação seguinte à espera: os planos por começar são antecipados.
create or replace function public.anular_plano(p_numero text, p_motivo text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_pedido uuid;
  v_nif text;
  v_fim date;
  r record;
begin
  if not exists (select 1 from public.produtor where user_id = auth.uid()) then
    raise exception 'Sem permissão.' using errcode = '42501';
  end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then
    raise exception 'Indique o motivo.';
  end if;
  update public.licenca set anulada_em = now(), motivo_anulacao = left(trim(p_motivo), 200)
    where numero_activacao = p_numero and anulada_em is null
    returning pedido_id, nif into v_pedido, v_nif;
  if v_pedido is null then
    raise exception 'Plano inexistente ou já anulado.';
  end if;
  update public.pedido set estado = 'anulado' where id = v_pedido;

  select greatest(current_date, coalesce(max(fim), current_date)) into v_fim
    from public.licenca where nif = v_nif and anulada_em is null and inicio <= current_date;
  for r in select l.numero_activacao, p.meses from public.licenca l join public.plano p on p.codigo = l.plano
      where l.nif = v_nif and l.anulada_em is null and l.inicio > current_date order by l.inicio loop
    update public.licenca set inicio = v_fim, fim = (v_fim + make_interval(months => r.meses))::date
      where numero_activacao = r.numero_activacao
      returning fim into v_fim;
  end loop;
end $$;


-- ===== 0015_gratis_sem_bloqueio.sql =====
-- O plano grátis não regista nem bloqueia computadores: saber um NIF não serve para ocupar o lugar de ninguém.
-- O Premium só se activa num computador com o código secreto.
create or replace function public.activar_computador(p_nif text, p_id text, p_codigo text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_nif text := upper(trim(p_nif));
  v_codigo text := upper(trim(coalesce(p_codigo, '')));
  v_max int;
  v_pc public.computador;
begin
  perform pg_advisory_xact_lock(hashtext(v_nif));
  select p.max_computadores into v_max
    from public.licenca l join public.plano p on p.codigo = l.plano
    where l.nif = v_nif and l.anulada_em is null and l.inicio <= current_date and l.fim > current_date
    order by l.inicio desc limit 1;
  if v_max is null then
    return 'gratis';
  end if;
  select * into v_pc from public.computador where nif = v_nif and id = p_id;
  if v_pc.com_codigo then
    return case when (select count(*) from public.computador
      where nif = v_nif and com_codigo and registado_em < v_pc.registado_em) < v_max then 'ok' else 'limite' end;
  end if;
  if v_codigo = '' then
    return 'gratis';
  end if;
  if not exists (select 1 from public.licenca where nif = v_nif and anulada_em is null
      and fim > current_date and numero_activacao = v_codigo) then
    return 'codigo';
  end if;
  if (select count(*) from public.computador where nif = v_nif and com_codigo) >= v_max then
    return 'limite';
  end if;
  insert into public.computador (nif, id, com_codigo) values (v_nif, p_id, true)
    on conflict (nif, id) do update set com_codigo = true;
  return 'ok';
end $$;
-- Registos antigos sem código deixam de ter efeito.
delete from public.computador where not com_codigo;


-- ===== 0016_endurecimento.sql =====
-- O Supabase dá EXECUTE a anon por defeito: retirar onde não é preciso.
revoke execute on function public.empresa_paga(uuid) from public, anon;
grant execute on function public.empresa_paga(uuid) to authenticated;
-- Funções criadas no futuro não ficam abertas sem um grant explícito.
alter default privileges in schema public revoke execute on functions from anon, authenticated;
alter default privileges revoke execute on functions from public;
revoke create on schema public from public, anon, authenticated;

-- A fotografia da gestão passa a ter um tamanho máximo.
create or replace function public.sincronizar_gestao(p_chave text, p_dados jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  select empresa_id into v_id from public.chave_sync
   where resumo = sha256(convert_to(p_chave, 'UTF8'));
  if v_id is null then
    raise exception 'Chave de sincronização inválida.' using errcode = '28000';
  end if;
  if jsonb_typeof(p_dados) is distinct from 'object' or octet_length(p_dados::text) > 5000000 then
    raise exception 'Dados de gestão inválidos ou demasiado grandes.';
  end if;
  insert into public.gestao values (v_id, p_dados)
  on conflict (empresa_id) do update set dados = excluded.dados;
end $$;

commit;
notify pgrst, 'reload config';
