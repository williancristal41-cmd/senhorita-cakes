-- =====================================================================
--  SENHORITA CAKES · Banco de dados (Supabase / Postgres)
--  Cole este arquivo inteiro em: Supabase > SQL Editor > New query > Run
--  Pode rodar mais de uma vez sem problema (é idempotente).
--
--  Banco compartilhado: estas tabelas ficam no projeto Supabase "wilfit",
--  todas com o prefixo sc_ para não misturar com as tabelas do outro app.
--
--  Como funciona o acesso:
--  * Cada "negócio" (a confeitaria) tem membros. Todos os dados têm
--    negocio_id e as regras RLS só deixam ver/alterar os dados do seu negócio.
--  * A primeira pessoa que entra no app cria o negócio. Depois disso, só entra
--    quem for convidado (os usuários do wilfit não veem nada).
--  * Para a sua esposa ver os mesmos dados: no app, em Relatórios >
--    Configurações > Equipe, adicione o e-mail dela. Quando ela criar a conta
--    com esse e-mail, entra direto no mesmo negócio.
--  * Pensando no futuro cardápio: tipos_doce e sabores têm "publico",
--    "descricao" e "foto_url", e pedidos têm "canal" (interno / cardapio).
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Negócio e equipe ----------
create table if not exists public.sc_negocios (
  id uuid primary key default gen_random_uuid(),
  nome text not null default 'Senhorita Cakes',
  criado_em timestamptz not null default now()
);

create table if not exists public.sc_membros (
  user_id uuid primary key references auth.users(id) on delete cascade,
  negocio_id uuid not null references public.sc_negocios(id) on delete cascade,
  email text not null,
  papel text not null default 'dono' check (papel in ('dono','membro')),
  criado_em timestamptz not null default now()
);
create index if not exists sc_membros_negocio_idx on public.sc_membros(negocio_id);

create table if not exists public.sc_convites (
  negocio_id uuid not null references public.sc_negocios(id) on delete cascade,
  email text not null,
  criado_em timestamptz not null default now(),
  primary key (negocio_id, email)
);
create index if not exists sc_convites_email_idx on public.sc_convites(lower(email));

-- Negócio do usuário logado (usado nas regras e como valor padrão)
create or replace function public.sc_meu_negocio()
returns uuid language sql stable security definer set search_path = public as $$
  select negocio_id from public.sc_membros where user_id = auth.uid()
$$;

-- Chamada pelo app depois do login: entra pelo convite ou cria o negócio
create or replace function public.sc_entrar_no_negocio()
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt()->>'email',''));
  v_neg uuid;
begin
  if v_uid is null then raise exception 'não autenticado'; end if;

  -- convite tem prioridade (ex.: esposa convidada)
  select negocio_id into v_neg from public.sc_convites where lower(email) = v_email limit 1;
  if v_neg is not null then
    insert into public.sc_membros(user_id, negocio_id, email, papel)
    values (v_uid, v_neg, v_email, 'membro')
    on conflict (user_id) do update set negocio_id = excluded.negocio_id;
    delete from public.sc_convites where lower(email) = v_email;
    return v_neg;
  end if;

  select negocio_id into v_neg from public.sc_membros where user_id = v_uid;
  if v_neg is not null then return v_neg; end if;

  -- este banco é compartilhado com outro app (wilfit): só a PRIMEIRA pessoa
  -- cria a confeitaria; as demais só entram com convite.
  if exists (select 1 from public.sc_negocios) then
    raise exception 'sem_acesso' using hint = 'Peça um convite para a dona/dono da confeitaria.';
  end if;

  insert into public.sc_negocios(nome) values ('Senhorita Cakes') returning id into v_neg;
  insert into public.sc_membros(user_id, negocio_id, email, papel) values (v_uid, v_neg, v_email, 'dono');
  insert into public.sc_parametros(negocio_id) values (v_neg) on conflict do nothing;
  return v_neg;
end $$;

-- ---------- Parâmetros ----------
create table if not exists public.sc_parametros (
  negocio_id uuid primary key default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  nome_loja text not null default 'Senhorita Cakes',
  whatsapp_loja text,
  meta_mensal numeric(12,2) not null default 5000,
  limite_pedidos_dia int not null default 5,
  antecedencia_min_dias int not null default 2,
  chave_pix text,
  atualizado_em timestamptz not null default now()
);

-- ---------- Catálogo (base do futuro cardápio) ----------
create table if not exists public.sc_tipos_doce (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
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

create table if not exists public.sc_sabores (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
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
create table if not exists public.sc_clientes (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  nome text not null,
  telefone text,
  origem text not null default 'WhatsApp' check (origem in ('WhatsApp','Instagram','Indicação','Outro')),
  endereco text,
  aniversario date,
  observacoes text,                             -- preferências, alergias, gostos, datas especiais
  exemplo boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists sc_clientes_negocio_idx on public.sc_clientes(negocio_id);

-- ---------- Pedidos ----------
create table if not exists public.sc_pedidos (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  cliente_id uuid references public.sc_clientes(id) on delete set null,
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
create index if not exists sc_pedidos_negocio_data_idx on public.sc_pedidos(negocio_id, data_entrega);
create index if not exists sc_pedidos_cliente_idx on public.sc_pedidos(cliente_id);

create table if not exists public.sc_itens_pedido (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  pedido_id uuid not null references public.sc_pedidos(id) on delete cascade,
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
create index if not exists sc_itens_pedido_idx on public.sc_itens_pedido(pedido_id);
create index if not exists sc_itens_negocio_idx on public.sc_itens_pedido(negocio_id);

-- ---------- Despesas ----------
create table if not exists public.sc_despesas (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  data date not null default current_date,
  categoria text not null default 'Ingredientes' check (categoria in ('Ingredientes','Embalagens','Gás','Energia/Água','Transporte','Equipamentos','Marketing','Outros')),
  descricao text,
  valor numeric(12,2) not null check (valor >= 0),
  exemplo boolean not null default false,
  criado_em timestamptz not null default now()
);
create index if not exists sc_despesas_negocio_data_idx on public.sc_despesas(negocio_id, data);

-- ---------- Segurança (RLS) ----------
alter table public.sc_negocios     enable row level security;
alter table public.sc_membros      enable row level security;
alter table public.sc_convites     enable row level security;
alter table public.sc_parametros   enable row level security;
alter table public.sc_tipos_doce   enable row level security;
alter table public.sc_sabores      enable row level security;
alter table public.sc_clientes     enable row level security;
alter table public.sc_pedidos      enable row level security;
alter table public.sc_itens_pedido enable row level security;
alter table public.sc_despesas     enable row level security;

do $$
declare t text;
begin
  -- tabelas de dados: tudo liberado só dentro do próprio negócio
  foreach t in array array['sc_parametros','sc_tipos_doce','sc_sabores','sc_clientes','sc_pedidos','sc_itens_pedido','sc_despesas'] loop
    execute format('drop policy if exists "negocio_rw" on public.%I', t);
    execute format($p$create policy "negocio_rw" on public.%I for all to authenticated
      using (negocio_id = (select public.sc_meu_negocio()))
      with check (negocio_id = (select public.sc_meu_negocio()))$p$, t);
  end loop;
end $$;

drop policy if exists "ver_meu_negocio" on public.sc_negocios;
create policy "ver_meu_negocio" on public.sc_negocios for select to authenticated
  using (id = (select public.sc_meu_negocio()));
drop policy if exists "editar_meu_negocio" on public.sc_negocios;
create policy "editar_meu_negocio" on public.sc_negocios for update to authenticated
  using (id = (select public.sc_meu_negocio())) with check (id = (select public.sc_meu_negocio()));

drop policy if exists "ver_equipe" on public.sc_membros;
create policy "ver_equipe" on public.sc_membros for select to authenticated
  using (negocio_id = (select public.sc_meu_negocio()));

drop policy if exists "convites_rw" on public.sc_convites;
create policy "convites_rw" on public.sc_convites for all to authenticated
  using (negocio_id = (select public.sc_meu_negocio()))
  with check (negocio_id = (select public.sc_meu_negocio()));

-- permissões da API (somente usuários logados; visitantes não veem nada)
revoke all on public.sc_negocios, public.sc_membros, public.sc_convites, public.sc_parametros, public.sc_tipos_doce,
  public.sc_sabores, public.sc_clientes, public.sc_pedidos, public.sc_itens_pedido, public.sc_despesas from anon;
grant select, insert, update, delete on public.sc_parametros, public.sc_tipos_doce, public.sc_sabores,
  public.sc_clientes, public.sc_pedidos, public.sc_itens_pedido, public.sc_despesas, public.sc_convites to authenticated;
grant select, update on public.sc_negocios to authenticated;
grant select on public.sc_membros to authenticated;
alter table public.sc_convites alter column negocio_id set default public.sc_meu_negocio();

revoke all on function public.sc_entrar_no_negocio() from public, anon;
grant execute on function public.sc_entrar_no_negocio() to authenticated;
revoke execute on function public.sc_meu_negocio() from public, anon;
grant execute on function public.sc_meu_negocio() to authenticated;

-- Os dados de exemplo são criados pelo próprio app (botão em Configurações),
-- marcados com exemplo = true, e podem ser apagados com um toque.
-- Para apagar manualmente:
--   delete from public.sc_pedidos  where exemplo; delete from public.sc_clientes where exemplo;
--   delete from public.sc_despesas where exemplo;


-- ---------- v1.2: observações e fotos das notas fiscais nas despesas ----------
alter table public.sc_despesas add column if not exists observacoes text;
alter table public.sc_despesas add column if not exists anexos jsonb not null default '[]'::jsonb;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('sc-notas', 'sc-notas', false, 5242880, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

-- cada confeitaria só vê/envia/apaga arquivos na pasta com o id dela
drop policy if exists "sc_notas_ver" on storage.objects;
create policy "sc_notas_ver" on storage.objects for select to authenticated
  using (bucket_id = 'sc-notas' and (storage.foldername(name))[1] = (select public.sc_meu_negocio())::text);
drop policy if exists "sc_notas_enviar" on storage.objects;
create policy "sc_notas_enviar" on storage.objects for insert to authenticated
  with check (bucket_id = 'sc-notas' and (storage.foldername(name))[1] = (select public.sc_meu_negocio())::text);
drop policy if exists "sc_notas_apagar" on storage.objects;
create policy "sc_notas_apagar" on storage.objects for delete to authenticated
  using (bucket_id = 'sc-notas' and (storage.foldername(name))[1] = (select public.sc_meu_negocio())::text);

-- ---------- v1.3: datas especiais (aniversários) para lembrar no ano seguinte ----------
create table if not exists public.sc_datas (
  id uuid primary key default gen_random_uuid(),
  negocio_id uuid not null default public.sc_meu_negocio() references public.sc_negocios(id) on delete cascade,
  cliente_id uuid references public.sc_clientes(id) on delete cascade,
  pedido_id uuid references public.sc_pedidos(id) on delete set null,
  pessoa text not null,
  tipo text not null default 'Aniversário',
  data date not null,
  observacoes text,
  contatos jsonb not null default '[]'::jsonb,   -- [{ano, acao, em}]
  criado_em timestamptz not null default now()
);
create index if not exists sc_datas_negocio_idx on public.sc_datas(negocio_id);
create index if not exists sc_datas_cliente_idx on public.sc_datas(cliente_id);
create index if not exists sc_datas_pedido_idx on public.sc_datas(pedido_id);
alter table public.sc_datas enable row level security;
drop policy if exists "negocio_rw" on public.sc_datas;
create policy "negocio_rw" on public.sc_datas for all to authenticated
  using (negocio_id = (select public.sc_meu_negocio()))
  with check (negocio_id = (select public.sc_meu_negocio()));
grant select, insert, update, delete on public.sc_datas to authenticated;

-- ---------- v1.4: cadastro de produtos com fotos ----------
alter table public.sc_tipos_doce add column if not exists categoria text;
alter table public.sc_tipos_doce add column if not exists tamanho text;
alter table public.sc_tipos_doce add column if not exists fotos jsonb not null default '[]'::jsonb;

-- fotos dos produtos ficam públicas (para o cardápio futuro); só a confeitaria envia/apaga
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('sc-produtos', 'sc-produtos', true, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;
drop policy if exists "sc_produtos_enviar" on storage.objects;
create policy "sc_produtos_enviar" on storage.objects for insert to authenticated
  with check (bucket_id = 'sc-produtos' and (storage.foldername(name))[1] = (select public.sc_meu_negocio())::text);
drop policy if exists "sc_produtos_apagar" on storage.objects;
create policy "sc_produtos_apagar" on storage.objects for delete to authenticated
  using (bucket_id = 'sc-produtos' and (storage.foldername(name))[1] = (select public.sc_meu_negocio())::text);

-- ---------- v1.5: página do orçamento para o cliente (link exclusivo) ----------
alter table public.sc_pedidos add column if not exists link_token uuid unique;
-- devolve só loja, 1º nome do cliente, dados do pedido e itens com foto; nada se o token não bater
create or replace function public.sc_orcamento_publico(p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'loja', jsonb_build_object('nome', coalesce(pr.nome_loja, 'Senhorita Cakes'), 'whatsapp', pr.whatsapp_loja, 'pix', pr.chave_pix),
    'pedido', jsonb_build_object(
      'data_entrega', p.data_entrega, 'hora_entrega', p.hora_entrega, 'tipo_entrega', p.tipo_entrega,
      'endereco_entrega', p.endereco_entrega, 'decoracao', p.decoracao, 'tema', p.tema, 'texto_bolo', p.texto_bolo,
      'observacoes', p.observacoes, 'desconto', p.desconto, 'taxa_entrega', p.taxa_entrega, 'valor_pago', p.valor_pago,
      'forma_pagamento', p.forma_pagamento, 'status_pagamento', p.status_pagamento, 'status', p.status, 'criado_em', p.criado_em),
    'cliente', jsonb_build_object('nome', split_part(coalesce(c.nome, ''), ' ', 1)),
    'itens', coalesce((
      select jsonb_agg(jsonb_build_object(
        'tipo_doce', i.tipo_doce, 'sabor', i.sabor, 'recheio', i.recheio, 'tamanho', i.tamanho,
        'quantidade', i.quantidade, 'valor_unit', i.valor_unit,
        'foto', coalesce(t.fotos->>0, t.foto_url), 'descricao', t.descricao) order by i.criado_em)
      from public.sc_itens_pedido i
      left join public.sc_tipos_doce t on t.negocio_id = i.negocio_id and t.nome = i.tipo_doce
      where i.pedido_id = p.id), '[]'::jsonb)
  )
  from public.sc_pedidos p
  left join public.sc_clientes c on c.id = p.cliente_id
  left join public.sc_parametros pr on pr.negocio_id = p.negocio_id
  where p.link_token = p_token and p_token is not null and p.status <> 'Cancelado'
$$;
grant execute on function public.sc_orcamento_publico(uuid) to anon, authenticated;
