// Regista o computador e devolve a licença assinada (RS256). A chave privada é o segredo CHAVE_LICENCA.
// Publicar com "Verify JWT" desligado.
import { createClient } from 'npm:@supabase/supabase-js@2';

const b64 = (b: Uint8Array) => btoa(String.fromCharCode(...b)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const texto = (o: unknown) => b64(new TextEncoder().encode(JSON.stringify(o)));
const DIAS = 30;

Deno.serve(async (pedido) => {
  try {
    const { p_nif, p_id, p_codigo } = await pedido.json();
    const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
    const ip = pedido.headers.get('cf-connecting-ip') ?? pedido.headers.get('x-forwarded-for')?.split(',')[0] ?? '?';
    const { data: dentro, error: erroLimite } = await db.rpc('contar_pedido', { p_chave: `licenca:${ip}`, p_max: 200 });
    if (erroLimite) throw erroLimite;
    if (!dentro) return new Response('Demasiados pedidos', { status: 429 });
    const nif = String(p_nif).trim().toUpperCase();
    const { data: estado, error } = await db.rpc('activar_computador', { p_nif: nif, p_id, p_codigo });
    if (error) throw error;
    if (estado !== 'ok') return Response.json({ estado });
    await db.from('computador').update({ visto_em: new Date().toISOString() }).eq('nif', nif).eq('id', p_id);
    const ate = new Date(Date.now() + DIAS * 864e5).toISOString().slice(0, 10);
    const der = Uint8Array.from(atob(Deno.env.get('CHAVE_LICENCA')!.trim()), (c) => c.charCodeAt(0));
    const chave = await crypto.subtle.importKey('pkcs8', der, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['sign']);
    const corpo = `${texto({ alg: 'RS256' })}.${texto({ nif, id: p_id, ate })}`;
    const assinatura = await crypto.subtle.sign('RSASSA-PKCS1-v1_5', chave, new TextEncoder().encode(corpo));
    return Response.json({ estado, licenca: `${corpo}.${b64(new Uint8Array(assinatura))}` });
  } catch (e) {
    console.error(e);
    return new Response('Erro', { status: 500 });
  }
});
