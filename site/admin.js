// A permissão é verificada na base de dados (tabela produtor); esta página só mostra e pede.
const el=id=>document.getElementById(id);
let token=null,renovar=null,vistos=null,pedidos=[],licencas=[];
const dia=d=>d.slice(0,10).split('-').reverse().join('/');
const nomes={anual:'Anual',semestral:'6 meses'};

async function pedir(caminho,corpo,repetido){
  const h={apikey:CONFIG.chave,'Content-Type':'application/json'};
  if(token)h.Authorization='Bearer '+token;
  let r;
  try{r=await fetch(CONFIG.url+caminho,{headers:h,...(corpo&&{method:'POST',body:JSON.stringify(corpo)})})}
  catch(x){throw new Error('Sem ligação ao servidor.')}
  const d=await r.json().catch(()=>null);
  if(r.ok)return d;
  // A sessão dura cerca de uma hora: renova-se sozinha para os avisos continuarem.
  if(r.status===401&&renovar&&!repetido){
    const chave=renovar;renovar=null;token=null;
    const s=await pedir('/auth/v1/token?grant_type=refresh_token',{refresh_token:chave},true);
    token=s.access_token;renovar=s.refresh_token;return pedir(caminho,corpo,true);
  }
  if(r.status===401){sair();throw new Error('A sessão expirou. Entre de novo.')}
  throw new Error((d&&(d.message||d.error_description||d.msg))||'Erro do servidor ('+r.status+').');
}
function sair(){token=null;renovar=null;vistos=null;document.title=titulo;pedidos=[];licencas=[];desenhar();el('painel').hidden=true;el('entrar').hidden=false}

function linha(textos){
  const p=document.createElement('p');p.textContent=textos.join(' · ');return p;
}
function desenhar(){
  const q=el('nif').value.trim().toUpperCase();
  const tem=x=>x.nif.includes(q);
  const pend=pedidos.filter(tem).map(x=>{
    const p=linha([x.nif,nomes[x.plano]||x.plano,'Ref. '+x.referencia,x.email||'sem email',dia(x.criado_em)]);
    const b=document.createElement('button');b.type='button';b.textContent='Conceder';
    b.onclick=()=>conceder(x,b);p.append(' ',b);return p;
  });
  const conc=licencas.filter(tem).map(x=>{
    const p=linha([x.nif,nomes[x.plano]||x.plano,'Activação '+x.numero_activacao,dia(x.inicio)+' a '+dia(x.fim)]);
    if(x.anulada_em){p.append(' · Anulado: '+x.motivo_anulacao);return p}
    const b=document.createElement('button');b.type='button';b.textContent='Anular';
    b.onclick=()=>anular(x,b);p.append(' ',b);return p;
  });
  el('pendentes').replaceChildren(...(pend.length?pend:[linha(['Nenhum pedido pendente.'])]));
  el('concedidos').replaceChildren(...(conc.length?conc:[linha(['Nenhum.'])]));
}
async function carregar(){
  const eu=await pedir('/rest/v1/produtor?select=user_id');
  if(!eu.length){sair();throw new Error('Esta conta não tem permissão.')}
  [pedidos,licencas]=await Promise.all([
    pedir('/rest/v1/pedido?estado=eq.pendente&order=criado_em'),
    pedir('/rest/v1/licenca?order=fim.desc&limit=1000')]);
  el('entrar').hidden=true;el('painel').hidden=false;desenhar();avisar();window.carregarContas?.();
}
const titulo=document.title;
function avisar(){
  document.title=pedidos.length?`(${pedidos.length}) ${titulo}`:titulo;
  const novos=vistos?pedidos.filter(x=>!vistos.has(x.id)):[];
  vistos=new Set(pedidos.map(x=>x.id));
  if(!novos.length)return;
  el('msg').textContent=`Pedidos novos: ${novos.map(x=>x.nif).join(', ')}`;
  // Alguns telemóveis não deixam criar notificações assim; o aviso na página fica na mesma.
  try{if(Notification.permission==='granted')new Notification('DH s.fact: pedido novo',{body:el('msg').textContent})}catch(x){}
}
setInterval(()=>{if(token)carregar().catch(x=>el('msg').textContent=x.message)},60000);
async function anular(x,b){
  const motivo=prompt(`Anular o plano ${x.numero_activacao} do NIF ${x.nif}?\nEscreva o motivo:`);
  if(!motivo)return;
  b.disabled=true;
  try{
    await pedir('/rest/v1/rpc/anular_plano',{p_numero:x.numero_activacao,p_motivo:motivo});
    await carregar();el('msg').textContent='Plano anulado.';
  }catch(e){el('msg').textContent=e.message;b.disabled=false}
}
async function conceder(x,b){
  if(!confirm(`Confirmou no banco a referência ${x.referencia}?\nConceder o plano ${nomes[x.plano]||x.plano} ao NIF ${x.nif}.`))return;
  b.disabled=true;el('msg').textContent='';
  try{
    const numero=await pedir('/rest/v1/rpc/conceder_plano',{p_pedido:x.id});
    await carregar();
    el('msg').textContent=`Plano concedido ao NIF ${x.nif}. Código de activação (entregue só ao cliente): ${numero}`;
    if(x.email){const a=document.createElement('a');a.textContent=' Enviar o código por email';a.href='mailto:'+encodeURIComponent(x.email)+'?subject='+encodeURIComponent('DH s.fact: código de activação')+'&body='+encodeURIComponent(`O seu plano foi activado. Código de activação: ${numero}\nNo programa, abra Planos, escreva o código e carregue em Activar.`);el('msg').append(a)}
  }catch(e){el('msg').textContent=e.message;b.disabled=false}
}
el('entrar').addEventListener('submit',async e=>{
  e.preventDefault();el('msg').textContent='';
  const d=e.target.elements;
  try{Notification.requestPermission()}catch(x){}
  try{
    const s=await pedir('/auth/v1/token?grant_type=password',{email:d.email.value,password:d.senha.value});
    token=s.access_token;renovar=s.refresh_token;d.senha.value='';await carregar();
  }catch(x){el('msg').textContent=x.message}
});
el('nif').addEventListener('input',desenhar);
el('actualizar').addEventListener('click',()=>carregar().catch(x=>el('msg').textContent=x.message));
el('sair').addEventListener('click',sair);
el('libertar').addEventListener('click',async()=>{
  const nif=el('nif').value.trim().toUpperCase();
  if(!/^[0-9A-Z]{9,14}$/.test(nif)){el('msg').textContent='Escreva o NIF completo na procura.';return}
  if(!confirm(`Libertar todos os computadores do NIF ${nif}? Voltam a registar-se quando abrirem o programa.`))return;
  try{
    const n=await pedir('/rest/v1/rpc/libertar_computadores',{p_nif:nif});
    el('msg').textContent=`Computadores libertados: ${n}.`;
  }catch(e){el('msg').textContent=e.message}
});
