-- =====================================================================
--  SENHORITA CAKES · Banco de dados (Supabase / Postgres)
--  Cole este arquivo inteiro em: Supabase > SQL Editor > New query > Run
--  Pode rodar mais de uma vez sem problema (é idempotente).
--
--  Como funciona o acesso:
--  * Cada "negócio" (a confeitaria) tem membros. Todos os dados têm
--    negocio_id e as regras RLS só deixam ver/alterar os dados do seu negócio.
--  * A primeira pessoa que entra no app cria o negócio automaticamente.
--  * Para a sua esposa ver os mesmos dados: no app, em Relatórios >
--    Configurações > Equipe, adicione o e-mail dela. Quando ela criar a conta
--    com esse e-mail, entra direto no mesmo negócio.
--  * Pensando no futuro cardápio: tipos_doce e sabores têm "publico",
--    "descricao" e "foto_url", e pedidos têm "canal" (interno / cardapio).
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Negócio e equipe ----------
create table if not exists public.negocios (
  id uuid primary key default gen_random_uuid(),
  nome text not null default 'Senhorita Cakes',
  criado_em timestamptz not null default now()
);

create table if not exists public.membros (
  user_id uuid primary key references auth.users(id) on delete cascade,
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  email text not null,
  papel text not null default 'dono' check (papel in ('dono','membro')),
  criado_em timestamptz not null default now()
);
create index if not exists membros_negocio_idx on public.membros(negocio_id);

create table if not exists public.convites (
  negocio_id uuid not null references public.negocios(id) on delete cascade,
  email text not null,
  criado_em timestamptz not null default now(),
  primary key (negocio_id, email)
);
create index if not exists convites_email_idx on public.convites(lower(email));

-- Negócio do usuário logado (usado nas regras e como valor padrão)
create or replace function public.meu_negocio()
returns uuid language sql stable security definer set search_path = public as $$
  select negocio_id from public.membros where user_id = auth.uid()
$$;

-- Chamada pelo app depois do login: entra pelo convite ou cria o negócio
create or replace function public.entrar_no_negocio()
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt()->>'email',''));
  v_neg uuid;
begin
  if v_uid is null then raise exception 'não autenticado'; end if;

  -- convite tem prioridade (ex.: esposa convidada)
  select negocio_id into v_neg from public.convites where lower(email) = v_email limit 1;
  if v_neg is not null then
    insert into public.membros(user_id, negocio_id, email, papel)
    values (v_uid, v_neg, v_email, 'membro')
    on conflict (user_id) do update set negocio_id = excluded.negocio_id;
    delete from public.convites where lower(email) = v_email;
    return v_neg;
  end if;

  select negocio_id into v_neg from public.membros where user_id = v_uid;
  if v_neg is not null then return v_neg; end if;

  insert into public.negocios(nome) values ('Senhorita Cakes') returning id into v_neg;
  insert into public.membros(user_id, negocio_id, email, papel) values (v_uid, v_neg, v_email, 'dono');
  insert into public.parametros(negocio_id) values (v_neg) on conflict do nothing;
  return v_neg;
end $$;

-- ---------- Parâmetros ----------
create table if not exists public.parametros (
  negocio_id uuid primary key default public.meu_negocio() references public.negocios(id) on delete cascade,
  nome_loja text not null default 'Senhorita Cakes',
  whatsapp_loja text,
  meta_mensal numeric(12,2) not null default 5000,
  limite_pedidos_dia int not null default 5,
  antecedencia_min_dias int not null default 2,
  chave_pix text,
  atualizado_em timestamptz not null default now()
);

-- ---------- Catálogo (base do futuro cardápio) ----------
create table if not exists public.tipos_doce (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  nome text not null,
  unidade text not null default 'un',          -- un, kg, cento, fatia...
  preco_base numeric(12,2) not null default 0, -- preço sugerido por unidade
  custo_unit numeric(12,2) not null default 0, -- custo estimado por unidade (margem)
  descricao text,
  foto_url text,
  publico boolean not null default false,      -- aparece no cardápio futuro
  ativo boolean not null default true,
  ordem int not null default 0,
  criado_em timestamptz not null default now(),
  unique (negocio_id, nome)
);

create table if not exists public.sabores (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  nome text not null,
  categoria text not null default 'sabor' check (categoria in ('sabor','recheio')),
  preco_extra numeric(12,2) not null default 0,
  ingredientes text,                            -- usado na lista de compras
  publico boolean not null default false,
  ativo boolean not null default true,
  criado_em timestamptz not null default now(),
  unique (negocio_id, nome, categoria)
);

-- ---------- Clientes ----------
create table if not exists public.clientes (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  nome text not null,
  telefone text,
  origem text not null default 'WhatsApp' check (origem in ('WhatsApp','Instagram','Indicação','Outro')),
  endereco text,
  aniversario date,
  observacoes text,                             -- preferências, alergias, gostos, datas especiais
  exemplo boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists clientes_negocio_idx on public.clientes(negocio_id);

-- ---------- Pedidos ----------
create table if not exists public.pedidos (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  cliente_id uuid references public.clientes(id) on delete set null,
  data_entrega date not null,
  hora_entrega time,
  tipo_entrega text not null default 'Retirada' check (tipo_entrega in ('Entrega','Retirada')),
  endereco_entrega text,
  decoracao text,
  tema text,
  texto_bolo text,
  observacoes text,                             -- desejos específicos (destaque no card)
  desconto numeric(12,2) not null default 0,
  taxa_entrega numeric(12,2) not null default 0,
  valor_pago numeric(12,2) not null default 0,  -- sinal/valor já recebido
  forma_pagamento text default 'Pix' check (forma_pagamento in ('Pix','Dinheiro','Cartão')),
  status_pagamento text not null default 'Não pago' check (status_pagamento in ('Não pago','Sinal pago','Pago')),
  status text not null default 'Orçamento' check (status in ('Orçamento','Confirmado','Em produção','Pronto','Entregue','Cancelado')),
  canal text not null default 'interno' check (canal in ('interno','cardapio')),
  confirmado_em timestamptz,
  entregue_em timestamptz,
  exemplo boolean not null default false,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists pedidos_negocio_data_idx on public.pedidos(negocio_id, data_entrega);
create index if not exists pedidos_cliente_idx on public.pedidos(cliente_id);

create table if not exists public.itens_pedido (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  pedido_id uuid not null references public.pedidos(id) on delete cascade,
  tipo_doce text not null,
  sabor text,
  recheio text,
  tamanho text,
  quantidade numeric(10,2) not null default 1 check (quantidade > 0),
  valor_unit numeric(12,2) not null default 0,
  custo_unit numeric(12,2) not null default 0,
  produzido boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists itens_pedido_idx on public.itens_pedido(pedido_id);
create index if not exists itens_negocio_idx on public.itens_pedido(negocio_id);

-- ---------- Despesas ----------
create table if not exists public.despesas (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.meu_negocio() references public.negocios(id) on delete cascade,
  data date not null default current_date,
  categoria text not null default 'Ingredientes' check (categoria in ('Ingredientes','Embalagens','Gás','Energia/Água','Transporte','Equipamentos','Marketing','Outros')),
  descricao text,
  valor numeric(12,2) not null check (valor >= 0),
  exemplo boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists despesas_negocio_data_idx on public.despesas(negocio_id, data);

-- ---------- Segurança (RLS) ----------
alter table public.negocios     enable row level security;
alter table public.membros      enable row level security;
alter table public.convites     enable row level security;
alter table public.parametros   enable row level security;
alter table public.tipos_doce   enable row level security;
alter table public.sabores      enable row level security;
alter table public.clientes     enable row level security;
alter table public.pedidos      enable row level security;
alter table public.itens_pedido enable row level security;
alter table public.despesas     enable row level security;

do $$
declare t text;
begin
  -- tabelas de dados: tudo liberado só dentro do próprio negócio
  foreach t in array array['parametros','tipos_doce','sabores','clientes','pedidos','itens_pedido','despesas'] loop
    execute format('drop policy if exists "negocio_rw" on public.%I', t);
    execute format($p$create policy "negocio_rw" on public.%I for all to authenticated
      using (negocio_id = (select public.meu_negocio()))
      with check (negocio_id = (select public.meu_negocio()))$p$, t);
  end loop;
end $$;

drop policy if exists "ver_meu_negocio" on public.negocios;
create policy "ver_meu_negocio" on public.negocios for select to authenticated
  using (id = (select public.meu_negocio()));
drop policy if exists "editar_meu_negocio" on public.negocios;
create policy "editar_meu_negocio" on public.negocios for update to authenticated
  using (id = (select public.meu_negocio())) with check (id = (select public.meu_negocio()));

drop policy if exists "ver_equipe" on public.membros;
create policy "ver_equipe" on public.membros for select to authenticated
  using (negocio_id = (select public.meu_negocio()));

drop policy if exists "convites_rw" on public.convites;
create policy "convites_rw" on public.convites for all to authenticated
  using (negocio_id = (select public.meu_negocio()))
  with check (negocio_id = (select public.meu_negocio()));

-- permissões da API (somente usuários logados; visitantes não veem nada)
revoke all on public.negocios, public.membros, public.convites, public.parametros, public.tipos_doce,
  public.sabores, public.clientes, public.pedidos, public.itens_pedido, public.despesas from anon;
grant select, insert, update, delete on public.parametros, public.tipos_doce, public.sabores,
  public.clientes, public.pedidos, public.itens_pedido, public.despesas, public.convites to authenticated;
grant select, update on public.negocios to authenticated;
grant select on public.membros to authenticated;
alter table public.convites alter column negocio_id set default public.meu_negocio();

revoke all on function public.entrar_no_negocio() from public, anon;
grant execute on function public.entrar_no_negocio() to authenticated;
revoke execute on function public.meu_negocio() from public, anon;
grant execute on function public.meu_negocio() to authenticated;

-- Os dados de exemplo são criados pelo próprio app (botão em Configurações),
-- marcados com exemplo = true, e podem ser apagados com um toque.
-- Para apagar manualmente:
--   delete from public.pedidos  where exemplo; delete from public.clientes where exemplo;
--   delete from public.despesas where exemplo;

-- v1.1: novas categorias de despesa (para bancos criados antes)
alter table public.despesas drop constraint if exists despesas_categoria_check;
alter table public.despesas add constraint despesas_categoria_check
  check (categoria in ('Ingredientes','Embalagens','Gás','Energia/Água','Transporte','Equipamentos','Marketing','Outros'));
