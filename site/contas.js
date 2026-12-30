// Contas empresariais: lista, suspensão com aviso prévio e reactivação. Usa pedir, el, linha e dia de admin.js.
// Os dados vêm dos clientes: só entram na página como texto.
let contas=[],suspensas=[],registo=[];
function botao(texto,fazer){
  const b=document.createElement('button');b.type='button';b.textContent=texto;
  b.onclick=async()=>{b.disabled=true;try{await fazer()}catch(x){el('msg').textContent=x.message}b.disabled=false};
  return b;
}
function mostrar(id,linhas){el(id).replaceChildren(...(linhas.length?linhas:[linha(['Nenhum.'])]))}
function desenharContas(){
  const q=el('nif').value.trim().toUpperCase(),empresas=new Map();
  for(const c of contas){
    if(!c.nif.includes(q))continue;
    if(!empresas.has(c.nif))empresas.set(c.nif,[]);
    empresas.get(c.nif).push(c);
  }
  const semana=new Date(Date.now()-7*864e5).toISOString();
  const activas=new Set(contas.filter(c=>c.visto_em>semana).map(c=>c.nif)).size;
  el('resumo').textContent=`${new Set(contas.map(c=>c.nif)).size} empresas · ${activas} activas nos últimos 7 dias · ${suspensas.length} com suspensão`;
  mostrar('contas',[...empresas].map(([nif,pcs])=>{
    const c=pcs[0],s=suspensas.find(x=>x.nif===nif);
    const p=linha([c.nome,nif,c.telefone||'sem telefone',c.email||'sem email',c.morada,
      `${pcs.length} computador(es)`,'versão '+c.versao,'visto em '+dia(c.visto_em)]);
    if(s)p.append(` · Suspensão em ${dia(s.bloqueia_em)}: ${s.motivo} `,botao('Reactivar',async()=>{
      if(!confirm(`Reactivar o NIF ${nif}?`))return;
      await pedir('/rest/v1/rpc/reactivar_conta',{p_nif:nif});await carregarContas();
    }));
    else p.append(' ',botao('Suspender',async()=>{
      const motivo=prompt(`Motivo da suspensão do NIF ${nif}:`);
      if(!motivo)return;
      const dias=Number(prompt('Dias de aviso antes de bloquear a emissão (1 a 60):','7'));
      if(!Number.isInteger(dias)||dias<1||dias>60){el('msg').textContent='Indique de 1 a 60 dias.';return}
      await pedir('/rest/v1/rpc/suspender_conta',{p_nif:nif,p_motivo:motivo,p_dias:dias});await carregarContas();
    }));
    return p;
  }));
  const hoje=new Date().toISOString().slice(0,10),limite=new Date(Date.now()+30*864e5).toISOString().slice(0,10);
  const ultimo=new Map();
  for(const l of licencas)if(!l.anulada_em&&(!ultimo.has(l.nif)||ultimo.get(l.nif)<l.fim))ultimo.set(l.nif,l.fim);
  mostrar('a-terminar',[...ultimo].filter(([nif,fim])=>nif.includes(q)&&fim>hoje&&fim<=limite).map(([nif,fim])=>{
    const c=contas.find(x=>x.nif===nif);
    return linha([c?c.nome:nif,nif,'termina em '+dia(fim),c?.telefone||'',c?.email||'']);
  }));
  mostrar('registo',registo.filter(r=>r.nif.includes(q)).map(r=>linha([dia(r.quando),r.nif,r.accao,r.motivo||''])));
}
async function carregarContas(){
  try{
    [contas,suspensas,registo]=await Promise.all([
      pedir('/rest/v1/conta?order=visto_em.desc&limit=1000'),
      pedir('/rest/v1/suspensao?order=criada_em.desc'),
      pedir('/rest/v1/registo_admin?order=quando.desc&limit=50')]);
    desenharContas();
  }catch(x){el('msg').textContent=x.message}
}
el('nif').addEventListener('input',desenharContas);
