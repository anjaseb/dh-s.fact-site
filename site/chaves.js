const b64=b=>btoa(String.fromCharCode(...new Uint8Array(b)));
document.getElementById('criar').addEventListener('click',async()=>{
  const k=await crypto.subtle.generateKey({name:'RSASSA-PKCS1-v1_5',modulusLength:2048,publicExponent:new Uint8Array([1,0,1]),hash:'SHA-256'},true,['sign','verify']);
  document.getElementById('publica').value=b64(await crypto.subtle.exportKey('spki',k.publicKey));
  document.getElementById('privada').value=b64(await crypto.subtle.exportKey('pkcs8',k.privateKey));
});
