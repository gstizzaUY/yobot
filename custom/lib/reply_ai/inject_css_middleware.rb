# lib/reply_ai/inject_css_middleware.rb
#
# Rack middleware que inyecta CSS de personalización de UI en el dashboard
# de Chatwoot sin modificar ningún archivo core.
# Se registra via config/initializers/reply_ai_middleware.rb
#
module ReplyAi
  class InjectCssMiddleware
    # CSS inyectado en cada respuesta HTML del dashboard (/app/*)
    # Usar selectores :has() + href para máxima estabilidad ante actualizaciones.
    CUSTOM_CSS = <<~'CSS'.freeze
      <style id="reply-ai-custom-css">
        /* ── Sub-items de Informes: ocultos SOLO PARA AGENTES: CSAT / SLA / Bot ── */
        /* (Resumen, Conversaciones, Agentes, Etiquetas, Bandeja y Equipo se muestran
           a los agentes; el role-gate desactiva este bloque para administradores.) */
        li.child-item:has(a[href*="/reports/sla"]),
        li.child-item:has(a[href*="/reports/csat"]),
        li.child-item:has(a[href*="/reports/bot"]) {
          display: none !important;
        }


        /* ── Ocultar panel central de estado vacío (sin conversaciones) ── */
        /* Root exacto de EmptyState.vue (combinación de clases única) */
        .flex-1.min-w-0.px-0.flex.flex-col.items-center.justify-center.h-full.bg-n-surface-1 {
          display: none !important;
        }

        /* ── Ocultar sección completa Campañas ── */
        li.grid:has(a[href*="/campaigns"]) {
          display: none !important;
        }

        /* ── Ocultar sección completa Centro de ayuda ── */
        li.grid:has(a[href*="/portals"]) {
          display: none !important;
        }

        /* ── Ocultar sección "Llamadas" (solo visible para administradores) ── */
        li.grid:has(a[href*="/calls"]) {
          display: none !important;
        }

        /* ── Ocultar sección "Capitán" (solo visible para administradores) ── */
        li.grid:has(a[href*="/captain"]) {
          display: none !important;
        }

        /* ── Ajustes: para agentes solo "Configuración de la cuenta" (/settings/general)
           y "Respuestas predeterminadas" (/settings/canned-response) ── */
        /* El role-gate desactiva este bloque para administradores (ven todo). */
        li.child-item:has(a[href*="/settings/"]):not(:has(a[href*="/settings/general"])):not(:has(a[href*="/settings/canned-response"])) {
          display: none !important;
        }

        /* ── Menú de perfil: estado del agente (En línea / Ocupado / Desconectado y
           desconexión automática, que definen a quién se reparten las derivaciones),
           "Cambiar apariencia", "Cerrar sesión" y nuestro ítem custom. Scoped a .w-80.bottom-12,
           exclusivo del DropdownBody del perfil. Cada ítem va envuelto en el <div> de
           CustomBrandPolicyWrapper (ul > div > li); los de la sección de estado están más
           adentro (ul > div.n-dropdown-section > ul > div > li) y no coinciden. ── */
        .bottom-12.w-80 > ul > div > li.n-dropdown-item:not(:has(.i-lucide-power)):not(:has(.i-lucide-palette)):not(#reply-ai-config-item) {
          display: none !important;
        }

        /* ── Ocultar botón "Redactar nueva conversación" (lápiz del sidebar) ── */
        /* Se excluye el botón "editar filtro" de ChatListHeader (mismo icono) */
        button:has(span.i-lucide-pen-line):not(#toggleConversationFilterButton) {
          display: none !important;
        }

        /* ── Ocultar botones de acción de contacto en panel lateral ── */
        button:has(span.i-ph-chat-circle-dots),
        button:has(span.i-ph-pencil-simple),
        button:has(span.i-ph-arrows-merge),
        button:has(span.i-ph-trash) {
          display: none !important;
        }

        /* ── Ocultar sección "Etiquetas de conversación" del panel lateral ── */
        .sidebar-labels-wrap,
        div:has(+ .sidebar-labels-wrap) {
          display: none !important;
        }

        /* ── Ocultar sección "Macros" del panel lateral ── */
        [data-reply-ai-hidden="macros"] {
          display: none !important;
        }

        /* ── Ocultar botones del reply box cuando el inbox es MercadoLibre ── */
        /* Activo solo cuando el JS detecta el inbox y agrega .reply-ai-meli-inbox al body */
        /* Emoji, nota de voz y firma: ocultos en TODOS los inboxs Meli (ML solo acepta texto) */
        body.reply-ai-meli-inbox .reply-box .left-wrap button:has(span.i-ph-smiley-sticker),
        body.reply-ai-meli-inbox .reply-box .left-wrap button:has(span.i-ph-microphone),
        body.reply-ai-meli-inbox .reply-box .left-wrap button:has(span.i-ph-signature) {
          display: none !important;
        }

        /* Adjuntos (clip): ocultos en pre-venta; visibles en post-venta/reclamos
           (el JS agrega .reply-ai-meli-attachments cuando el inbox admite archivos) */
        body.reply-ai-meli-inbox:not(.reply-ai-meli-attachments) .reply-box .left-wrap button:has(span.i-ph-paperclip),
        body.reply-ai-meli-inbox:not(.reply-ai-meli-attachments) .reply-box .left-wrap .file-uploads {
          display: none !important;
        }

        /* ── Ocultar botón copilot/IA (+) del top panel cuando es MercadoLibre ── */
        body.reply-ai-meli-inbox .reply-box button:has(span.i-ph-sparkle-fill) {
          display: none !important;
        }

        /* ── Imagen de la nota privada "DETALLES DEL PRODUCTO" (pre-venta): bordes redondeados ── */
        /* La imagen lleva el query param cw_image_width (set por el workflow questions_main). */
        img[src*="cw_image_width"] {
          border-radius: 8px;
        }

        /* ── Ocultar pill lateral derecho (detalles de contacto / copilot) ── */
        /* SidepanelSwitch.vue: ButtonGroup con esta combinación única de clases.
           Para agentes (el role-gate desactiva este bloque para admins). */
        .absolute.top-36.ltr\:right-2.\!z-20 {
          display: none !important;
        }
      </style>

      <script id="reply-ai-role-gate">
        // Decide el rol en el cliente: el SPA conoce al usuario real (el login
        // por token no crea sesión Warden server-side). Si es SuperAdmin o
        // administrador de la CUENTA ACTIVA, desactiva las restricciones CSS.
        (function () {
          var STYLE_ID = 'reply-ai-custom-css';
          var privileged = false;
          var known = false;

          window.__replyAiIsPrivileged = function () { return known && privileged; };

          function getStore() {
            var appEl = document.getElementById('app');
            return appEl && appEl.__vue_app__
              ? appEl.__vue_app__.config.globalProperties.$store
              : null;
          }

          // Para agentes: el pill lateral está oculto por CSS, pero el panel
          // puede haber quedado abierto de antes (o abrirse con Alt+O) → cerrarlo.
          function closeRestrictedPanels() {
            var store = getStore();
            if (!store) return;
            var current = store.getters.getUISettings || {};
            if (current.is_contact_sidebar_open || current.is_copilot_panel_open) {
              store.dispatch('updateUISettings', {
                uiSettings: Object.assign({}, current, {
                  is_contact_sidebar_open: false,
                  is_copilot_panel_open: false,
                }),
              });
            }
          }

          function evaluate() {
            var store = getStore();
            if (!store) return;
            var user = store.getters.getCurrentUser;
            if (!user || !user.id) return;
            var isPrivileged =
              user.type === 'SuperAdmin' ||
              store.getters.getCurrentRole === 'administrator';
            known = true;
            if (isPrivileged !== privileged) {
              privileged = isPrivileged;
              var style = document.getElementById(STYLE_ID);
              if (style) style.disabled = privileged;
              document.documentElement.setAttribute(
                'data-reply-ai-privileged',
                String(privileged)
              );
            }
            if (!isPrivileged) closeRestrictedPanels();
          }

          // Re-evalúa al cambiar de cuenta (navegación client-side) sin recargar.
          setInterval(evaluate, 500);
          evaluate();
        })();
      </script>

      <script id="reply-ai-reports-patch">
        // Permisos de rutas para AGENTES:
        //  - Informes: Resumen, Conversaciones, Agentes, Etiquetas, Bandeja y Equipo
        //    (CSAT / SLA / Bot quedan solo para administradores; el CSS los oculta).
        //  - Ajustes: "Configuración de la cuenta" (/settings/general) es el primer
        //    hijo accesible → al clickear "Ajustes" el sidebar navega ahí ✓.
        (function () {
          var AGENT_REPORT_ROUTES = [
            'account_overview_reports',
            'conversation_reports',
            'agent_reports_index', 'agent_reports',
            'label_reports_index', 'label_reports',
            'inbox_reports_index', 'inbox_reports',
            'team_reports_index', 'team_reports',
          ];

          function allowAgent(route) {
            if (!route.meta || !route.meta.permissions) return;
            if (!route.meta.permissions.includes('agent')) {
              route.meta.permissions.push('agent');
            }
          }

          function patchPermissions() {
            var appEl = document.getElementById('app');
            if (!appEl || !appEl.__vue_app__) {
              setTimeout(patchPermissions, 300);
              return;
            }
            var router = appEl.__vue_app__.config.globalProperties.$router;
            if (!router) return;
            router.getRoutes().forEach(function (r) {
              if (AGENT_REPORT_ROUTES.indexOf(r.name) !== -1) {
                allowAgent(r);
                return;
              }
              var path = String(r.path || '');
              if (path.includes('/settings/general')) allowAgent(r);
            });
          }
          patchPermissions();
        })();
      </script>

      <script id="reply-ai-meli-detector">
        (function () {
          var MELI_KEYWORD = 'MercadoLibre';
          var BODY_CLASS   = 'reply-ai-meli-inbox';
          // Post-venta y reclamos admiten adjuntos en ML → el clip queda visible
          var ATTACH_CLASS = 'reply-ai-meli-attachments';
          var ATTACH_REGEX = /post-?venta|reclamo/i;
          // La mensajería de post-venta de ML admite 350 caracteres: contador en la caja de respuesta.
          var ML_LIMIT_REGEX = /post-?venta/i;
          var ML_MAX_LENGTH = 350;
          var COUNTER_ID = 'reply-ai-ml-counter';

          function getStore() {
            var appEl = document.getElementById('app');
            return appEl && appEl.__vue_app__
              ? appEl.__vue_app__.config.globalProperties.$store
              : null;
          }

          function meliInboxName(store) {
            try {
              var conversation = store.getters.getSelectedChat;
              var inbox = conversation && conversation.inbox_id
                ? store.getters['inboxes/getInbox'](conversation.inbox_id)
                : null;
              var name = (inbox && inbox.name) || '';
              return name.includes(MELI_KEYWORD) ? name : null;
            } catch (e) {
              return null;
            }
          }

          // Muestra "N / 350" al responder (no en notas privadas) en las bandejas de post-venta de ML;
          // en rojo si se pasa: Mercado Libre rechaza el mensaje.
          function updateMlCounter(inboxName) {
            var box = document.querySelector('.reply-box');
            var counter = document.getElementById(COUNTER_ID);
            var applies = box && inboxName && ML_LIMIT_REGEX.test(inboxName) && !box.classList.contains('is-private');
            if (!applies) {
              if (counter) counter.remove();
              return;
            }
            var editor = box.querySelector('.ProseMirror');
            var length = editor ? editor.innerText.replace(/\n$/, '').length : 0;
            if (!counter) {
              counter = document.createElement('div');
              counter.id = COUNTER_ID;
              box.appendChild(counter);
            }
            var text = length + ' / ' + ML_MAX_LENGTH;
            if (counter.textContent !== text) counter.textContent = text;
            counter.classList.toggle('reply-ai-ml-counter-over', length > ML_MAX_LENGTH);
          }

          function checkInbox() {
            var store = getStore();
            if (!store) return;

            // Inbox de la conversación activa desde el store (funciona también
            // con un solo inbox, a diferencia del nombre en el header).
            var inboxName = meliInboxName(store);
            if (inboxName) {
              document.body.classList.add(BODY_CLASS);
              document.body.classList.toggle(ATTACH_CLASS, ATTACH_REGEX.test(inboxName));
            } else {
              document.body.classList.remove(BODY_CLASS);
              document.body.classList.remove(ATTACH_CLASS);
            }
            updateMlCounter(inboxName);

            // Ocultar acordeón de Macros detectando el h5 con texto "Macros"
            // (igual en en/es/pt_BR). Solo para usuarios restringidos: los
            // privilegiados conservan la UI completa.
            // h5 → button.drag-handle → div.text-sm (AccordionItem) → woot-feature-toggle
            var restricted = !(window.__replyAiIsPrivileged && window.__replyAiIsPrivileged());
            document.querySelectorAll('.drag-handle h5').forEach(function(h5) {
              if (h5.textContent.trim() === 'Macros') {
                var btn = h5.closest('button.drag-handle');
                if (btn && btn.parentElement && btn.parentElement.parentElement) {
                  var wrapper = btn.parentElement.parentElement;
                  if (restricted) {
                    wrapper.setAttribute('data-reply-ai-hidden', 'macros');
                  } else {
                    wrapper.removeAttribute('data-reply-ai-hidden');
                  }
                }
              }
            });
          }

          var timer = null;
          var observer = new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () {
              timer = null;
              checkInbox();
            }, 150);
          });

          function start() {
            var app = document.getElementById('app');
            if (!app) { setTimeout(start, 200); return; }
            observer.observe(app, { childList: true, subtree: true });
            checkInbox();
          }

          start();
        })();
      </script>

    CSS

    # CSS inyectado para TODOS los usuarios (el role-gate no lo apaga).
    # Oculta el identificador del canal (hash) que Chatwoot muestra al lado del
    # nombre en la lista de Canales (ChannelLeaf.vue, canales API).
    ALL_USERS_CSS = <<~'CSS'.freeze
      <style id="reply-ai-custom-css-all">
        [data-test-id="channel-identifier"],
        [data-test-id="channel-leaf-label"] > span[aria-hidden="true"] {
          display: none !important;
        }

        /* Contador de caracteres de Mercado Libre (post-venta: 350) en la caja de respuesta. */
        #reply-ai-ml-counter {
          align-self: flex-end;
          padding: 0 0.75rem 0.25rem;
          font-size: 0.75rem;
          color: rgb(var(--slate-11));
        }
        #reply-ai-ml-counter.reply-ai-ml-counter-over {
          color: rgb(var(--ruby-9));
          font-weight: 600;
        }
      </style>
    CSS

    # Script del link "Configuración Bot" — se inyecta para TODOS los usuarios.
    # getHref() usa el Vue store como fuente principal del account_id, con
    # fallback al path de la URL. Esto asegura que el link sea correcto para
    # admins que navegan entre múltiples cuentas.
    CONFIG_LINK_JS = <<~'JS'.freeze
      <script id="reply-ai-config-link">
        (function () {
          var ITEM_ID = 'reply-ai-config-item';

          function getAccountId() {
            // Fuente 1: Vue store getter (sincronizado con vue-router via vuex-router-sync)
            var appEl = document.getElementById('app');
            if (appEl && appEl.__vue_app__) {
              var store = appEl.__vue_app__.config.globalProperties.$store;
              if (store) {
                var id = store.getters['getCurrentAccountId'];
                if (id) { return id; }
              }
            }
            // Fuente 2: data-account-id del selector de cuentas del sidebar
            // Vue lo actualiza reactivamente al cambiar de cuenta
            var switcher = document.getElementById('sidebar-account-switcher');
            if (switcher && switcher.dataset && switcher.dataset.accountId) {
              return switcher.dataset.accountId;
            }
            // Fuente 3: URL path
            var m = window.location.pathname.match(/\/app\/accounts\/(\d+)/);
            if (m) { return m[1]; }
            return null;
          }

          function getHref() {
            var id = getAccountId();
            return id ? '/dashboard?account_id=' + id : '/dashboard';
          }

          function modify() {
            // Ya existe: solo actualizar href con la cuenta activa
            var existing = document.getElementById(ITEM_ID);
            if (existing) {
              var ea = existing.querySelector('a');
              if (ea) { ea.href = getHref(); }
              return;
            }

            // El dropdown está abierto cuando existe span.i-lucide-power
            var powerSpan = document.querySelector('span.i-lucide-power');
            if (!powerSpan) { return; }

            var logoutLi      = powerSpan.closest('li.n-dropdown-item');
            if (!logoutLi) { return; }

            var logoutWrapper = logoutLi.parentElement;                      // <div> CustomBrandPolicyWrapper
            var ul            = logoutWrapper && logoutWrapper.parentElement; // <ul class="n-dropdown-body">
            if (!ul || ul.tagName !== 'UL') { return; }

            var li = document.createElement('li');
            li.id        = ITEM_ID;
            li.className = 'n-dropdown-item';

            var a = document.createElement('a');
            a.href      = getHref();
            a.className = 'flex text-left rtl:text-right items-center p-2 reset-base text-sm text-n-slate-12 w-full border-0 hover:bg-n-alpha-2 rounded-lg gap-3';
            // capture:true + stopImmediatePropagation evita que cualquier listener
            // de la página intercepte la navegación
            a.addEventListener('click', function (e) {
              e.preventDefault();
              e.stopImmediatePropagation();
              window.location.href = getHref();
            }, true);

            var icon = document.createElement('span');
            icon.className = 'i-lucide-settings size-4 text-n-slate-11';
            a.appendChild(icon);
            a.appendChild(document.createTextNode(' Configuración Bot'));
            li.appendChild(a);

            ul.insertBefore(li, logoutWrapper);
          }

          // Observer con debounce (evita correr en cada mutación del DOM) +
          // intervalo de baja frecuencia como red de seguridad.
          var timer = null;
          new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () {
              timer = null;
              modify();
            }, 150);
          }).observe(document.documentElement, { childList: true, subtree: true });

          setInterval(modify, 1000);

          modify();
        })();
      </script>

      <script id="reply-ai-claim-mediation-banner">
        // Banner de mediación: la conversación activa tiene la label reclamo-mediacion →
        // los mensajes llegan a MercadoLibre (mediación), no al comprador.
        (function () {
          var BANNER_CLASS = 'reply-ai-claim-mediation-banner';

          function getStore() {
            var appEl = document.getElementById('app');
            if (!appEl || !appEl.__vue_app__) return null;
            return appEl.__vue_app__.config.globalProperties.$store || null;
          }

          function activeConversationLabels(store) {
            try {
              var conv = store.getters.getSelectedChat;
              if (!conv || !conv.id) return [];
              return store.getters['conversationLabels/getConversationLabels'](conv.id) || [];
            } catch (e) {
              return [];
            }
          }

          function isMediation(labels) {
            return labels.some(function (l) { return (l.title || l) === 'reclamo-mediacion'; });
          }

          function removeBanner() {
            var el = document.querySelector('.' + BANNER_CLASS);
            if (el) el.remove();
          }

          function updateBanner() {
            var store = getStore();
            if (!store) return;
            if (!isMediation(activeConversationLabels(store))) {
              removeBanner();
              return;
            }
            if (document.querySelector('.' + BANNER_CLASS)) return;
            var el = document.createElement('div');
            el.className = BANNER_CLASS;
            el.style.cssText = [
              'position:fixed', 'top:68px', 'left:50%', 'transform:translateX(-50%)',
              'z-index:9999', 'background:#FEF3C7', 'color:#92400E',
              'font-size:12px', 'font-weight:700', 'padding:7px 14px',
              'border-radius:9999px', 'border:1px solid #FDE68A',
              'box-shadow:0 2px 8px rgba(0,0,0,.12)', 'white-space:nowrap'
            ].join(';') + ';';
            el.textContent = 'Reclamo en mediación: los mensajes llegan a MercadoLibre, no al comprador.';
            document.body.appendChild(el);
          }

          setInterval(updateBanner, 1500);

          // Observer con debounce (evita correr en cada mutación del DOM)
          var timer = null;
          new MutationObserver(function () {
            if (timer) return;
            timer = setTimeout(function () {
              timer = null;
              updateBanner();
            }, 150);
          }).observe(document.documentElement, { childList: true, subtree: true });

          updateBanner();
        })();
      </script>
    JS

    def initialize(app)
      @app = app
    end

    def call(env)
      status, headers, body = @app.call(env)

      # Solo intervenir en rutas del dashboard de Chatwoot; el login no necesita nada
      path = env['PATH_INFO'].to_s
      return [status, headers, body] unless path.start_with?('/app')
      return [status, headers, body] if path == '/app/login'

      content_type = headers['Content-Type'] || headers['content-type'] || ''
      return [status, headers, body] unless content_type.include?('text/html')

      # Leer y reconstruir el body
      full_body = +''
      body.each { |chunk| full_body << chunk }
      body.close if body.respond_to?(:close)

      if full_body.include?('</head>')
        # El rol se decide client-side (role gate): se inyecta siempre el payload completo
        full_body.sub!('</head>', "#{CUSTOM_CSS}#{ALL_USERS_CSS}#{CONFIG_LINK_JS}</head>")
        headers['Content-Length'] = full_body.bytesize.to_s
      end

      [status, headers, [full_body]]
    end
  end
end
