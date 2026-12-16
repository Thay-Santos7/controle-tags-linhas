# Controle de TAGs por Avanço de Linha • V4.0

Aplicação independente para a equipe de obra. Interface HTML responsiva sem biblioteca externa de frontend; armazenamento centralizado no Supabase. A sincronização de leitura ocorre a cada 15 segundos enquanto a página está visível e após cada operação.

## Implantação

- Publique `index.html` e `config.js` via GitHub Pages a partir da branch main, pasta / (root). A disponibilidade de Pages para repositórios privados depende do plano do GitHub. Nunca publique a planilha operacional, arquivos de backup, senha ou chaves secretas.
- O `config.js` contém a URL e a chave **publishable**, que são próprias para o cliente. Não substitua por chave secreta ou service_role.
- A base e o histórico são mantidos no banco. Todas as tabelas de dados ficam no schema privado, com RLS e nenhum acesso direto do cliente. As funções RPC verificam o usuário e perfil em cada requisição. O controle de autorização depende de confirmação do e-mail no Supabase Auth e de uma lista de membros ativa.
- O projeto Supabase já precisa ter o schema aplicado. `schema.sql` documenta a estrutura para um projeto separado; não execute novamente sobre o banco existente.
- Crie a conta Auth da administradora autorizada pelo Supabase (Authentication > Users > Add user) ou por “Criar conta” na tela de login e confirme o e-mail. As contas de colaboradores também precisam de autorização pelo painel Base de dados > Gestão de acessos.
- O envio de e-mail de autenticação depende da configuração SMTP do projeto; configure um provedor adequado se a equipe não receber confirmações. Configure também a URL do site e os redirecionamentos permitidos em Authentication > URL Configuration.
- Administrador: importa novas medições, gerencia acessos, registra e cancela registros. Operador: registra e cancela seus próprios registros. Visualizador: consulta os dados da equipe.
- Não há regravação offline: o servidor valida quantidades, duplicidade por código e concorrência por linha. Lotes por quantidade não identificam os códigos individuais. Exporte backups pelo painel.
- A previsão é max(1, arredondar(comprimento/6)) para comprimento positivo; zero avanço equivale a zero TAGs de demanda pelo avanço. TIEs e extravasores são excluídos. A metragem ausente não é inferida, e as linhas permanecem na base.

## Testes

O SQL foi testado no projeto com contas e lançamentos descartáveis em uma transação revertida, incluindo perfis, snapshot, registro em lote, duplicidade, limite, cancelamento e bloqueio de acesso não autorizado. A interface deve ser validada em navegador com contas reais após a publicação.
