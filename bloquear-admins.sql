-- Os administradores das empresas deixam de poder ler dados pela web.
-- O envio de dados pelo programa e o painel do produtor continuam a funcionar.
revoke select on public.empresa, public.membro, public.documento, public.recibo, public.artigo,
  public.gestao, public.vendas_por_dia, public.por_receber, public.stock_em_falta from authenticated;
