const f=document.getElementById('pedido'),msg=document.getElementById('msg'),botao=f.querySelector('button');
const cab={apikey:CONFIG.chave,'Content-Type':'application/json'};
const kz=c=>(c/100).toLocaleString('pt-PT',{minimumFractionDigits:2})+' Kz';

f.elements.nif.value=new URLSearchParams(location.search).get('nif')||'';
document.getElementById('banco').textContent=BANCO.iban
  ?`Titular: ${BANCO.titular} · Banco: ${BANCO.banco} · IBAN: ${BANCO.iban}`
  :'Dados bancários por definir.';

async function carregar(){
  try{
    const r=await fetch(CONFIG.url+'/rest/v1/plano?select=codigo,nome,preco_cent&order=meses',{headers:cab});
    if(!r.ok)throw 0;
    const planos=await r.json();
    f.elements.plano.replaceChildren(...planos.map(p=>{
      const o=new Option(`${p.nome} – ${p.preco_cent?kz(p.preco_cent):'preço por definir'}`,p.codigo);
      o.disabled=!p.preco_cent;return o;
    }));
    // Sem preço ou sem IBAN, não se pede dinheiro a ninguém.
    const livre=[...f.elements.plano.options].find(o=>!o.disabled);
    if(livre){livre.selected=true;botao.disabled=!BANCO.iban}
  }catch(x){msg.textContent='Não foi possível carregar os planos. Verifique a ligação e recarregue.'}
}
f.addEventListener('submit',async e=>{
  e.preventDefault();botao.disabled=true;msg.textContent='A enviar…';
  const d=f.elements;
  try{
    const r=await fetch(CONFIG.url+'/rest/v1/rpc/enviar_pedido',{method:'POST',headers:cab,body:JSON.stringify({
      p_nif:d.nif.value.trim().toUpperCase(),p_plano:d.plano.value,p_referencia:d.referencia.value.trim(),p_email:d.email.value.trim()})});
    if(!r.ok)throw 0;
    d.referencia.value='';
    msg.textContent='Pedido enviado. O plano é activado depois de confirmarmos o pagamento.';
  }catch(x){msg.textContent='Não foi possível enviar. Confirme o NIF e a referência e tente de novo.'}
  botao.disabled=false;
});
carregar();

// Dentro do programa: avisa que a página abriu e bloqueia o menu do botão direito (que mostraria o endereço).
if(window.parent!==window){
  document.addEventListener('contextmenu',e=>e.preventDefault());
  window.parent.postMessage('planos-pronto','*');
}
