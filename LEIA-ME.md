# Etapa. — MVP (web app)

Uma página só (`index.html`) que funciona de duas maneiras:

- **Modo demo** (como vem): as contas e os dados ficam só no navegador de quem a abre. Serve para veres e testares o fluxo. A primeira conta criada é administradora.
- **Modo real**: cada pessoa tem a sua conta (email + palavra-passe, com confirmação por email) e os dados ficam numa base de dados no Supabase.

## O que já faz
- Criar conta / entrar / sair (o nome tem de ser o das classificações).
- Lista de circuitos (dois **de exemplo**, porque os reais ainda não estão definidos).
- Entrar num circuito.
- Reclamar uma etapa: prova, data, distância, dorsal, nome na classificação e link da classificação.
- Fila de validação para o administrador: compara o nome da conta com o da classificação, avisa se a distância não chega, e pede o tempo oficial para aprovar ou um motivo para rejeitar.
- Medalha em grafite que vai ganhando o anel dourado a cada etapa e fica em ouro quando o circuito está completo.
- Botão "Quero a medalha física" (regista o interesse, sem pagamento — preço provisório).
- Botão "Reportar" e lista de reportes para o administrador.
- **Estante de medalhas:** o atleta regista qualquer prova (esteja ou não num circuito). Fica logo na estante como "não verificada"; pode pedir verificação (dorsal + link) e o administrador valida no separador "Estante". As provas validadas em circuitos aparecem sozinhas.
- **Partilha:** a estante é privada por defeito; o atleta pode torná-la pública e partilhar um link. A página pública nunca mostra o email, o dorsal nem os links das classificações.
- **Notificações (sininho):** avisos quando uma prova da estante ou uma etapa é aprovada/rejeitada (com o motivo) e quando um circuito fica completo. São criadas pela própria base de dados (gatilhos), ninguém as consegue forjar pela app. Preparado para "parabéns" e outros avisos.
- **Amigos:** só pré-visualização (botões desativados, pessoas de exemplo).
- Regras anti-fraude na base de dados: cada dorsal só pode ser reclamado uma vez por prova; um pedido ativo por etapa; o atleta não consegue aprovar os próprios pedidos.

## Pôr em modo real (cerca de 20 minutos)
1. Cria conta grátis em https://supabase.com e um projeto novo (região: Europa, ex.: Frankfurt ou Paris).
2. No projeto, abre **SQL Editor**, cola o conteúdo de `supabase/schema.sql` e carrega em **Run**.
3. Em **Project Settings → API**, copia o **Project URL** e a chave **anon public**.
4. No `index.html`, preenche no topo do script:
   ```js
   SUPABASE_URL: "https://xxxx.supabase.co",
   SUPABASE_ANON_KEY: "eyJ...",
   ```
   (A chave anon é pública por natureza; a segurança está nas regras da base de dados. **Nunca** uses a chave `service_role` aqui.)
5. Publica a pasta num alojamento estático grátis, por exemplo Netlify (arrasta a pasta para https://app.netlify.com/drop) ou Vercel.
6. No Supabase, em **Authentication → URL Configuration**, põe o endereço do site em **Site URL** (para o link do email de confirmação voltar ao sítio certo).
7. Cria a tua conta na app e depois, no SQL Editor:
   ```sql
   update public.profiles set is_admin = true where email = 'o-teu@email.pt';
   ```

## Antes de abrir ao público (ainda falta)
- Política de privacidade e termos (RGPD) — revisão com advogado.
- Apagar conta pela própria app.
- Recuperar palavra-passe.
- Emails do Supabase em português e com remetente próprio (SMTP).
- Pagamento da medalha física e morada de envio.
- Gerir circuitos pela app (por agora são criados por SQL).
- Revisão de segurança.
