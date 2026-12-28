// Passo 11.2: início de sessão. Só lê; as permissões são garantidas pela base de dados (RLS).
const el=id=>document.getElementById(id);
// A sessão dura enquanto o separador estiver aberto.
let token=sessionStorage.getItem('token');

async function pedir(caminho,opcoes={}){
  const h={apikey:CONFIG.chave,'Content-Type':'application/json'};
  if(token)h.Authorization='Bearer '+token;
  let r;
  try{r=await fetch(CONFIG.url+caminho,{...opcoes,headers:h})}
  catch(x){throw new Error('Sem ligação ao servidor.')}
  const d=await r.json().catch(()=>null);
  if(r.ok)return d;
  if(r.status===401){terminar();throw new Error('A sessão expirou. Entre de novo.')}
  throw new Error(r.status===400&&caminho.startsWith('/auth/')?'Email ou senha errados.':'Erro do servidor ('+r.status+').');
}
function terminar(){token=null;sessionStorage.removeItem('token');el('empresas').replaceChildren();el('painel').hidden=true;el('entrar').hidden=false}

const kz=c=>(c/100).toLocaleString('pt-PT',{minimumFractionDigits:2,maximumFractionDigits:2})+' Kz';
const qtd=m=>(m/1000).toLocaleString('pt-PT',{maximumFractionDigits:3});
const dia=d=>d.split('-').reverse().join('/');
// O Supabase devolve no máximo 1000 linhas por pedido: pede-se por partes.
async function todas(caminho){
  const v=[];
  for(;;){
    const parte=await pedir(caminho+'&limit=1000&offset='+v.length);
    v.push(...parte);
    if(parte.length<1000)return v;
  }
}
function tabela(titulo,cabecalho,linhas,vazio){
  const h=document.createElement('h3');h.textContent=titulo;
  if(!linhas.length){const p=document.createElement('p');p.textContent=vazio;return [h,p]}
  const caixa=document.createElement('div'),t=document.createElement('table');caixa.className='rolar';
  [cabecalho,...linhas].forEach((l,i)=>{
    const tr=t.insertRow();
    l.forEach(v=>{const c=document.createElement(i?'td':'th');c.textContent=v;tr.append(c)});
  });
  caixa.append(t);return [h,caixa];
}
async function resumos(id){
  const f='empresa_id=eq.'+encodeURIComponent(id);
  // "Hoje" na hora de Angola (UTC+1); os últimos 30 dias incluem o de hoje.
  const desde=new Date(Date.now()+36e5-29*864e5).toISOString().slice(0,10);
  const [vendas,aberto,stock]=await Promise.all([
    todas(`/rest/v1/vendas_por_dia?${f}&data_documento=gte.${desde}&order=data_documento.desc`),
    todas(`/rest/v1/por_receber?${f}&order=data_documento,documento_no`),
    todas(`/rest/v1/stock_em_falta?${f}&order=codigo`)]);
  const soma=(v,k)=>v.reduce((s,x)=>s+x[k],0);
  return [
    ...tabela('Vendas, últimos 30 dias: '+kz(soma(vendas,'total_cent')),['Dia','Documentos','IVA','Total'],
      vendas.map(x=>[dia(x.data_documento),x.documentos,kz(x.iva_cent),kz(x.total_cent)]),'Sem vendas neste período.'),
    ...tabela('Por receber: '+kz(soma(aberto,'em_aberto_cent')),['Data','Documento','Cliente','Em aberto'],
      aberto.map(x=>[dia(x.data_documento),x.documento_no,x.cliente_nome,kz(x.em_aberto_cent)]),'Nada por receber.'),
    ...tabela('Stock em falta: '+stock.length,['Código','Artigo','Stock','Mínimo'],
      stock.map(x=>[x.codigo,x.descricao,qtd(x.stock_milesimos),qtd(x.stock_minimo_milesimos)]),'Nenhum artigo em falta.')];
}

// Consulta com pesquisa e, quando há data, filtro por período. Mostra no máximo 200 linhas.
function consulta(titulo,cabecalho,dados,celulas,data){
  const d=document.createElement('details'),r=document.createElement('summary'),res=document.createElement('div');
  r.textContent=titulo+' ('+dados.length+')';
  const campo=(rotulo,tipo)=>{const l=document.createElement('label'),i=document.createElement('input');l.textContent=rotulo;i.type=tipo;l.append(i);d.append(l);return i};
  d.append(r);
  const q=campo('Pesquisar','search');
  const de=data&&campo('De','date'),ate=data&&campo('Até','date');
  const linhas=dados.map(x=>({c:celulas(x),d:data?x[data]:''}));
  function filtrar(){
    const t=q.value.trim().toLocaleLowerCase('pt');
    const v=linhas.filter(l=>(!t||l.c.join(' ').toLocaleLowerCase('pt').includes(t))
      &&(!de||!de.value||l.d>=de.value)&&(!ate||!ate.value||l.d<=ate.value));
    const nota=document.createElement('p');
    nota.textContent=v.length>200?'A mostrar 200 de '+v.length+'. Use a pesquisa'+(data?' ou as datas.':'.'):v.length+' resultado(s).';
    res.replaceChildren(nota,...tabela('',cabecalho,v.slice(0,200).map(l=>l.c),'Sem resultados.').slice(1));
  }
  [q,de,ate].forEach(i=>i&&i.addEventListener('input',filtrar));
  d.append(res);filtrar();return d;
}
async function consultas(id){
  const f='empresa_id=eq.'+encodeURIComponent(id);
  const [docs,recibos,artigos]=await Promise.all([
    todas(`/rest/v1/documento?${f}&order=data_documento.desc,documento_no.desc`),
    todas(`/rest/v1/recibo?${f}&order=data_documento.desc,documento_no.desc`),
    todas(`/rest/v1/artigo?${f}&order=codigo`)]);
  const g=(await pedir(`/rest/v1/gestao?${f}&select=dados`))[0]?.dados;
  const hora=m=>dia(m.slice(0,10))+m.slice(10,16);
  const com=(v,chave,campo)=>v.map(x=>({...x,[chave]:x[campo].slice(0,10)}));
  const gestao=g?[
    consulta('Caixa: movimentos',['Data','Utilizador','Descrição','Valor'],com(g.caixa,'data','momento'),
      x=>[hora(x.momento),x.utilizador,x.descricao,kz(x.valor_cent)],'data'),
    consulta('Fechos de caixa',['Data','Utilizador','Esperado','Contado','Diferença'],com(g.fechos,'data','momento'),
      x=>[hora(x.momento),x.utilizador,kz(x.esperado_cent),kz(x.contado_cent),kz(x.contado_cent-x.esperado_cent)],'data'),
    consulta('Compras',['Data','Fornecedor','Artigo','Factura','Quantidade','Custo unitário'],g.compras,
      x=>[dia(x.data),x.fornecedor,x.artigo,x.factura,qtd(x.quantidade_milesimos),kz(x.custo_unit_cent)],'data'),
    consulta('Contas a pagar',['Vence','Fornecedor','Descrição','Valor','Estado'],g.contas,
      x=>[dia(x.vence),x.fornecedor,x.descricao,kz(x.valor_cent),x.pago_em?'Pago em '+dia(x.pago_em):'Por pagar'],'vence'),
    consulta('Recibos estornados',['Data','Recibo','Cliente','Valor','Motivo'],g.estornos||[],
      x=>[dia(x.data),x.recibo,x.cliente,kz(x.valor_cent),x.motivo],'data'),
    consulta('Lucro bruto por mês',['Mês','Artigo','Vendas sem IVA','Custo','Lucro'],g.lucro,
      x=>[dia(x.mes),x.artigo,kz(x.vendas_cent),kz(x.custo_cent),kz(x.vendas_cent-x.custo_cent)])
  ]:[];
  return [
    ...gestao,
    consulta('Todos os documentos',['Data','Documento','Cliente','NIF','Estabelecimento','Total','Em aberto','Referência'],docs,
      x=>[dia(x.data_documento),x.documento_no,x.cliente_nome,x.cliente_nif,x.estabelecimento,kz(x.total_cent),kz(x.em_aberto_cent),x.referencia_no||''],'data_documento'),
    consulta('Recibos',['Data','Recibo','Cliente','Forma','Total'],recibos,
      x=>[dia(x.data_documento),x.documento_no,x.cliente_nome,x.forma_pagamento,kz(x.total_cent)],'data_documento'),
    consulta('Artigos e stock',['Código','Artigo','Tipo','Preço','Stock','Mínimo','Estado'],artigos,
      x=>[x.codigo,x.descricao,x.tipo==='produto'?'Produto':'Serviço',kz(x.preco_cent),x.tipo==='produto'?qtd(x.stock_milesimos):'—',x.tipo==='produto'?qtd(x.stock_minimo_milesimos):'—',x.activo?'Activo':'Inactivo'])];
}

async function mostrar(){
  el('entrar').hidden=true;el('painel').hidden=false;el('msg').textContent='A carregar…';
  try{
    const lista=await pedir('/rest/v1/empresa?select=id,nome,nif,actualizado_em&order=nome');
    // textContent: os nomes vêm da base e nunca são interpretados como HTML.
    el('empresas').replaceChildren(...await Promise.all(lista.map(async e=>{
      const s=document.createElement('article'),t=document.createElement('h2'),p=document.createElement('p');
      t.textContent=e.nome;
      p.textContent='NIF '+e.nif+'. '+(e.actualizado_em?'Actualizado em '+new Date(e.actualizado_em).toLocaleString('pt-PT',{timeZone:'Africa/Luanda'})+'.':'Ainda sem dados enviados.');
      const plano=await pedir('/rest/v1/rpc/estado_licenca',{method:'POST',body:JSON.stringify({p_nif:e.nif})});
      if(!plano.length){
        const n=document.createElement('p');
        n.textContent='A consulta online faz parte do plano pago. Renove no programa, no menu Planos.';
        s.append(t,n);return s;
      }
      s.append(t,p,...await resumos(e.id),...await consultas(e.id));return s;
    })));
    el('msg').textContent=lista.length?'':'Esta conta não tem acesso a nenhuma empresa.';
  }catch(x){el('msg').textContent=x.message}
}
el('entrar').addEventListener('submit',async ev=>{
  ev.preventDefault();
  const f=ev.target,b=f.querySelector('button');b.disabled=true;el('msg').textContent='';
  try{
    const d=await pedir('/auth/v1/token?grant_type=password',{method:'POST',body:JSON.stringify({email:f.elements.email.value,password:f.elements.senha.value})});
    token=d.access_token;sessionStorage.setItem('token',token);f.reset();await mostrar();
  }catch(x){el('msg').textContent=x.message}
  b.disabled=false;
});
el('mudar').addEventListener('submit',async ev=>{
  ev.preventDefault();
  const f=ev.target,b=f.querySelector('button'),diz=t=>el('msg-senha').textContent=t;
  const {actual,nova,repetida}=f.elements;
  if(nova.value.length<10)return diz('A nova palavra-passe precisa de 10 caracteres ou mais.');
  if(nova.value!==repetida.value)return diz('As duas palavras-passe novas não são iguais.');
  b.disabled=true;diz('A guardar…');
  try{
    // Confirma a palavra-passe actual antes de a trocar.
    const {email}=await pedir('/auth/v1/user');
    let s;
    try{s=await pedir('/auth/v1/token?grant_type=password',{method:'POST',body:JSON.stringify({email,password:actual.value})})}
    catch(x){throw new Error('Não foi possível confirmar a palavra-passe actual.')}
    token=s.access_token;sessionStorage.setItem('token',token);
    await pedir('/auth/v1/user',{method:'PUT',body:JSON.stringify({password:nova.value})});
    f.reset();
    try{await pedir('/auth/v1/logout?scope=others',{method:'POST'});diz('Palavra-passe mudada.')}
    catch(x){diz('Palavra-passe mudada, mas não foi possível terminar as outras sessões.')}
  }catch(x){diz(x.message)}
  b.disabled=false;
});
el('sair').addEventListener('click',()=>{terminar();el('msg').textContent=''});
if(token)mostrar();else el('entrar').hidden=false;
