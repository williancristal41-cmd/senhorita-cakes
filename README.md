# Senhorita Cakes · Gestão de pedidos

App web (um único `index.html`) para controle de pedidos, agenda, produção, clientes e financeiro da confeitaria Senhorita Cakes.

- **App:** `index.html` (HTML + CSS + JS, sem build). Dados na nuvem via Supabase, com login por e-mail e senha.
- **Banco:** `supabase.sql` (tabelas, regras RLS por negócio, convites de equipe). Tabelas com prefixo `sc_` no projeto Supabase compartilhado (wilfit).
- **Publicação:** GitHub Pages servindo a branch `main`.

Login com e-mail e senha; a primeira pessoa vira dona e convida as demais.
