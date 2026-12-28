# Instalar o site do DH s.fact

## 1. Base de dados (Supabase)
1. Crie um projecto NOVO em supabase.com.
2. SQL Editor: cole `supabase/instalar.sql` inteiro e corra UMA vez.
   (Se já correu migrações nesse projecto, não use este ficheiro.)
3. Authentication: desligue o registo de novos utilizadores, exija no mínimo 10 caracteres na palavra-passe.
4. Authentication > Users: crie a sua conta de produtor e a(s) conta(s) de administrador de cada empresa.
5. SQL Editor (troque os valores):

       insert into public.produtor (user_id)
       select id from auth.users where email = 'produtor@exemplo.com';

       select public.criar_empresa('Nome da empresa', 'NIF');  -- guarde a chave, só aparece uma vez

       insert into public.membro (user_id, empresa_id, admin)
       select u.id, e.id, true from auth.users u, public.empresa e
        where u.email = 'admin@exemplo.com' and e.nif = 'NIF';

6. Preços (em cêntimos: 1 Kz = 100):

       update public.plano set preco_cent = VALOR_EM_CENTIMOS where codigo = 'semestral';
       update public.plano set preco_cent = VALOR_EM_CENTIMOS where codigo = 'anual';

## 2. Função das licenças
1. Edge Functions: crie `licenca` com o conteúdo de `supabase/funcao-licenca.ts`, com "Verify JWT" desligado.
2. Crie as chaves abrindo `site-produtor/chaves.html` (no projecto) no seu computador.
3. A chave PRIVADA vai no segredo `CHAVE_LICENCA` do Supabase. Nunca a ponha no site nem no GitHub.

## 3. Sites
1. Em `site/config.js` e `painel-produtor/config.js` ponha o URL do projecto e a chave pública (anon/publishable).
   Nunca a chave service_role/secret.
2. Em `site/planos/banco.js` ponha titular, banco e IBAN.
3. Publique `site/` no domínio principal e `painel-produtor/` à parte (outro endereço, que não se divulga).
   Os cabeçalhos de segurança vão em `vercel.json` (Vercel) e `_headers` (Netlify, Cloudflare Pages).

## 4. Programa
Com o domínio, preencha `ferramentas/definir-dominio.mjs` e volte a compilar.
