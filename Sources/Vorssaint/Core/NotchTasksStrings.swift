// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// The Tasks page: the input line, the groups, the empty state, the quiet
/// sync status, and the Todoist connection in Settings.
struct NotchTasksStrings {
    let title: String
    let description: String
    let addPlaceholder: String
    let empty: String
    let overdue: String
    let today: String
    let tomorrow: String
    let later: String
    let noDate: String
    let syncing: String
    /// `%1$d` is the count of queued operations.
    let offlineFormat: String
    let tokenRejected: String
    let syncFailed: String
    let connected: String
    let connect: String
    let disconnect: String
    let tokenPlaceholder: String
    let tokenHint: String
    let moveNote: String
    /// The band of tasks waiting on Steven, above the list.
    let waitingTitle: String
    /// Approves a waiting task, on its row.
    let approve: String
    /// `%1$d` is the count of tasks the agents are working on.
    let withAgentsFormat: String
    /// `%1$@` is the capitalized agent a half-typed line heads to.
    let goesToFormat: String
}

extension FeatureStrings {
    static func notchTasks(_ language: AppLanguage) -> NotchTasksStrings {
        switch language {
        case .enUS: return NotchTasksStrings(
            title: "Tasks",
            description: "Write a line, press Return, tick the circle. A paper task list in the Dynamic Island.",
            addPlaceholder: "Add a task…",
            empty: "Nothing due. Write a line above.",
            overdue: "Overdue",
            today: "Today",
            tomorrow: "Tomorrow",
            later: "Later",
            noDate: "No date",
            syncing: "Syncing…",
            offlineFormat: "Offline · %1$d waiting",
            tokenRejected: "Todoist token rejected, reconnect in Settings",
            syncFailed: "Sync failed, will retry",
            connected: "Connected",
            connect: "Connect",
            disconnect: "Disconnect",
            tokenPlaceholder: "Todoist API token",
            tokenHint: "Find it in Todoist Settings › Integrations › Developer",
            moveNote: "Connecting moves this Mac’s local tasks into Todoist.",
            waitingTitle: "Waiting on you",
            approve: "Approve",
            withAgentsFormat: "%1$d with agents",
            goesToFormat: "goes to %1$@"
        )
        case .es: return NotchTasksStrings(
            title: "Tareas",
            description: "Escribe una línea, pulsa Retorno, marca el círculo. Una lista de tareas en papel en la Dynamic Island.",
            addPlaceholder: "Añade una tarea…",
            empty: "Nada pendiente. Escribe una línea arriba.",
            overdue: "Vencidas",
            today: "Hoy",
            tomorrow: "Mañana",
            later: "Más tarde",
            noDate: "Sin fecha",
            syncing: "Sincronizando…",
            offlineFormat: "Sin conexión · %1$d en espera",
            tokenRejected: "Token de Todoist rechazado, vuelve a conectarlo en Ajustes",
            syncFailed: "Falló la sincronización, se reintentará",
            connected: "Conectado",
            connect: "Conectar",
            disconnect: "Desconectar",
            tokenPlaceholder: "Token de API de Todoist",
            tokenHint: "Está en Ajustes de Todoist › Integraciones › Desarrollador",
            moveNote: "Al conectar, las tareas locales de este Mac se mueven a Todoist.",
            waitingTitle: "Esperándote",
            approve: "Aprobar",
            withAgentsFormat: "%1$d con agentes",
            goesToFormat: "va a %1$@"
        )
        case .ptBR: return NotchTasksStrings(
            title: "Tarefas",
            description: "Escreva uma linha, pressione Return, marque o círculo. Uma lista de tarefas de papel na Dynamic Island.",
            addPlaceholder: "Adicionar uma tarefa…",
            empty: "Nada pendente. Escreva uma linha acima.",
            overdue: "Atrasadas",
            today: "Hoje",
            tomorrow: "Amanhã",
            later: "Depois",
            noDate: "Sem data",
            syncing: "Sincronizando…",
            offlineFormat: "Sem conexão · %1$d aguardando",
            tokenRejected: "Token do Todoist rejeitado, reconecte nos Ajustes",
            syncFailed: "Falha na sincronização, tentando de novo",
            connected: "Conectado",
            connect: "Conectar",
            disconnect: "Desconectar",
            tokenPlaceholder: "Token de API do Todoist",
            tokenHint: "Ele está em Ajustes do Todoist › Integrações › Desenvolvedor",
            moveNote: "Ao conectar, as tarefas locais deste Mac vão para o Todoist.",
            waitingTitle: "Aguardando você",
            approve: "Aprovar",
            withAgentsFormat: "%1$d com agentes",
            goesToFormat: "vai para %1$@"
        )
        case .de: return NotchTasksStrings(
            title: "Aufgaben",
            description: "Eine Zeile schreiben, Return drücken, den Kreis abhaken. Eine Aufgabenliste aus Papier in der Dynamic Island.",
            addPlaceholder: "Aufgabe hinzufügen…",
            empty: "Nichts fällig. Schreibe oben eine Zeile.",
            overdue: "Überfällig",
            today: "Heute",
            tomorrow: "Morgen",
            later: "Später",
            noDate: "Kein Datum",
            syncing: "Synchronisieren…",
            offlineFormat: "Offline · %1$d wartend",
            tokenRejected: "Todoist-Token abgelehnt, in den Einstellungen erneut verbinden",
            syncFailed: "Synchronisierung fehlgeschlagen, wird wiederholt",
            connected: "Verbunden",
            connect: "Verbinden",
            disconnect: "Trennen",
            tokenPlaceholder: "Todoist-API-Token",
            tokenHint: "Zu finden unter Todoist-Einstellungen › Integrationen › Entwickler",
            moveNote: "Beim Verbinden wandern die lokalen Aufgaben dieses Macs zu Todoist.",
            waitingTitle: "Warten auf dich",
            approve: "Freigeben",
            withAgentsFormat: "%1$d bei Agenten",
            goesToFormat: "geht an %1$@"
        )
        case .fr: return NotchTasksStrings(
            title: "Tâches",
            description: "Écrivez une ligne, appuyez sur Retour, cochez le cercle. Une liste de tâches en papier dans la Dynamic Island.",
            addPlaceholder: "Ajouter une tâche…",
            empty: "Rien à faire. Écrivez une ligne ci-dessus.",
            overdue: "En retard",
            today: "Aujourd’hui",
            tomorrow: "Demain",
            later: "Plus tard",
            noDate: "Sans date",
            syncing: "Synchronisation…",
            offlineFormat: "Hors ligne · %1$d en attente",
            tokenRejected: "Jeton Todoist refusé, reconnectez-vous dans Réglages",
            syncFailed: "Échec de synchronisation, nouvel essai imminent",
            connected: "Connecté",
            connect: "Connecter",
            disconnect: "Déconnecter",
            tokenPlaceholder: "Jeton API Todoist",
            tokenHint: "Dans Réglages Todoist › Intégrations › Développeur",
            moveNote: "La connexion déplace les tâches locales de ce Mac vers Todoist.",
            waitingTitle: "En attente de toi",
            approve: "Approuver",
            withAgentsFormat: "%1$d chez les agents",
            goesToFormat: "va à %1$@"
        )
        case .it: return NotchTasksStrings(
            title: "Attività",
            description: "Scrivi una riga, premi Invio, spunta il cerchio. Un elenco di attività di carta nella Dynamic Island.",
            addPlaceholder: "Aggiungi un’attività…",
            empty: "Niente in scadenza. Scrivi una riga qui sopra.",
            overdue: "In ritardo",
            today: "Oggi",
            tomorrow: "Domani",
            later: "Più tardi",
            noDate: "Senza data",
            syncing: "Sincronizzazione…",
            offlineFormat: "Offline · %1$d in attesa",
            tokenRejected: "Token Todoist rifiutato, riconnettiti nelle Impostazioni",
            syncFailed: "Sincronizzazione non riuscita, nuovo tentativo a breve",
            connected: "Connesso",
            connect: "Connetti",
            disconnect: "Disconnetti",
            tokenPlaceholder: "Token API Todoist",
            tokenHint: "Lo trovi in Impostazioni di Todoist › Integrazioni › Sviluppatore",
            moveNote: "La connessione sposta le attività locali di questo Mac in Todoist.",
            waitingTitle: "In attesa di te",
            approve: "Approva",
            withAgentsFormat: "%1$d con gli agenti",
            goesToFormat: "va a %1$@"
        )
        case .tr: return NotchTasksStrings(
            title: "Görevler",
            description: "Bir satır yaz, Return tuşuna bas, daireyi işaretle. Dynamic Island içinde kağıt gibi bir görev listesi.",
            addPlaceholder: "Görev ekle…",
            empty: "Yapılacak bir şey yok. Yukarıya bir satır yaz.",
            overdue: "Gecikmiş",
            today: "Bugün",
            tomorrow: "Yarın",
            later: "Sonra",
            noDate: "Tarihsiz",
            syncing: "Eşitleniyor…",
            offlineFormat: "Çevrimdışı · %1$d bekliyor",
            tokenRejected: "Todoist jetonu reddedildi, Ayarlar içinde yeniden bağlanın",
            syncFailed: "Eşitleme başarısız, yeniden denenecek",
            connected: "Bağlı",
            connect: "Bağlan",
            disconnect: "Bağlantıyı kes",
            tokenPlaceholder: "Todoist API jetonu",
            tokenHint: "Todoist Ayarları › Entegrasyonlar › Geliştirici altında bulunur",
            moveNote: "Bağlanınca bu Mac üzerindeki yerel görevler Todoist içine taşınır.",
            waitingTitle: "Seni bekliyor",
            approve: "Onayla",
            withAgentsFormat: "%1$d aracıda",
            goesToFormat: "%1$@ adlı araca gider"
        )
        case .ru: return NotchTasksStrings(
            title: "Задачи",
            description: "Напишите строку, нажмите Return, отметьте кружок. Бумажный список задач в Dynamic Island.",
            addPlaceholder: "Добавить задачу…",
            empty: "Ничего не запланировано. Напишите строку выше.",
            overdue: "Просрочено",
            today: "Сегодня",
            tomorrow: "Завтра",
            later: "Позже",
            noDate: "Без даты",
            syncing: "Синхронизация…",
            offlineFormat: "Нет сети · %1$d в очереди",
            tokenRejected: "Токен Todoist отклонён, подключитесь заново в Настройках",
            syncFailed: "Ошибка синхронизации, повторная попытка",
            connected: "Подключено",
            connect: "Подключить",
            disconnect: "Отключить",
            tokenPlaceholder: "API-токен Todoist",
            tokenHint: "Он находится в Настройках Todoist › Интеграции › Для разработчиков",
            moveNote: "При подключении локальные задачи этого Mac перейдут в Todoist.",
            waitingTitle: "Ждут тебя",
            approve: "Одобрить",
            withAgentsFormat: "%1$d у агентов",
            goesToFormat: "к %1$@"
        )
        case .sk: return NotchTasksStrings(
            title: "Úlohy",
            description: "Napíšte riadok, stlačte Return, odškrtnite krúžok. Papierový zoznam úloh v Dynamic Island.",
            addPlaceholder: "Pridať úlohu…",
            empty: "Nič nečaká. Napíšte riadok vyššie.",
            overdue: "Po termíne",
            today: "Dnes",
            tomorrow: "Zajtra",
            later: "Neskôr",
            noDate: "Bez dátumu",
            syncing: "Synchronizuje sa…",
            offlineFormat: "Offline · %1$d čaká",
            tokenRejected: "Token Todoist odmietnutý, pripojte sa znova v Nastaveniach",
            syncFailed: "Synchronizácia zlyhala, skúsim znova",
            connected: "Pripojené",
            connect: "Pripojiť",
            disconnect: "Odpojiť",
            tokenPlaceholder: "API token Todoist",
            tokenHint: "Nájdete ho v Nastaveniach Todoist › Integrácie › Vývojár",
            moveNote: "Pripojením sa presunú lokálne úlohy tohto Macu do Todoist.",
            waitingTitle: "Čakajú na teba",
            approve: "Schváliť",
            withAgentsFormat: "%1$d u agentov",
            goesToFormat: "ide na %1$@"
        )
        case .ja: return NotchTasksStrings(
            title: "タスク",
            description: "1行書いて、Returnを押して、丸にチェック。Dynamic Islandの中の紙のタスクリスト。",
            addPlaceholder: "タスクを追加…",
            empty: "予定はありません。上に1行書いてください。",
            overdue: "期限切れ",
            today: "今日",
            tomorrow: "明日",
            later: "後で",
            noDate: "日付なし",
            syncing: "同期中…",
            offlineFormat: "オフライン · %1$d 件待機中",
            tokenRejected: "Todoistトークンが拒否されました、設定で再接続してください",
            syncFailed: "同期に失敗しました、再試行します",
            connected: "接続済み",
            connect: "接続",
            disconnect: "切断",
            tokenPlaceholder: "Todoist APIトークン",
            tokenHint: "Todoistの設定 › 連携 › 開発者で確認できます",
            moveNote: "接続すると、このMacのローカルタスクはTodoistに移動します。",
            waitingTitle: "承認待ち",
            approve: "承認する",
            withAgentsFormat: "エージェント作業中 %1$d件",
            goesToFormat: "%1$@へ引き継ぐ"
        )
        case .ko: return NotchTasksStrings(
            title: "작업",
            description: "한 줄 쓰고 Return을 누르고 동그라미에 표시하세요. Dynamic Island 속 종이 작업 목록입니다.",
            addPlaceholder: "작업 추가…",
            empty: "할 일이 없습니다. 위에 한 줄 쓰세요.",
            overdue: "기한 지남",
            today: "오늘",
            tomorrow: "내일",
            later: "나중에",
            noDate: "날짜 없음",
            syncing: "동기화 중…",
            offlineFormat: "오프라인 · %1$d개 대기 중",
            tokenRejected: "Todoist 토큰이 거부됐습니다, 설정에서 다시 연결하세요",
            syncFailed: "동기화 실패, 다시 시도합니다",
            connected: "연결됨",
            connect: "연결",
            disconnect: "연결 해제",
            tokenPlaceholder: "Todoist API 토큰",
            tokenHint: "Todoist 설정 › 통합 › 개발자에서 확인할 수 있습니다",
            moveNote: "연결하면 이 Mac의 로컬 작업이 Todoist로 이동합니다.",
            waitingTitle: "승인 대기 중",
            approve: "승인",
            withAgentsFormat: "에이전트 작업 중 %1$d개",
            goesToFormat: "%1$@에게 전달"
        )
        case .uk: return NotchTasksStrings(
            title: "Задачі",
            description: "Напишіть рядок, натисніть Return, позначте кружечок. Паперовий список задач у Dynamic Island.",
            addPlaceholder: "Додати задачу…",
            empty: "Нічого не заплановано. Напишіть рядок вище.",
            overdue: "Прострочено",
            today: "Сьогодні",
            tomorrow: "Завтра",
            later: "Пізніше",
            noDate: "Без дати",
            syncing: "Синхронізація…",
            offlineFormat: "Немає мережі · %1$d у черзі",
            tokenRejected: "Токен Todoist відхилено, підключіться знову в Налаштуваннях",
            syncFailed: "Помилка синхронізації, повторна спроба",
            connected: "Підключено",
            connect: "Підключити",
            disconnect: "Відключити",
            tokenPlaceholder: "API-токен Todoist",
            tokenHint: "Він знаходиться в Налаштуваннях Todoist › Інтеграції › Для розробників",
            moveNote: "Під час підключення локальні задачі цього Mac перейдуть у Todoist.",
            waitingTitle: "Чекають на тебе",
            approve: "Схвалити",
            withAgentsFormat: "%1$d в агентів",
            goesToFormat: "до %1$@"
        )
        case .zhHans: return NotchTasksStrings(
            title: "任务",
            description: "写一行，按 Return，勾选圆圈。灵动岛中的纸质任务清单。",
            addPlaceholder: "添加任务…",
            empty: "暂无事项。在上方写一行吧。",
            overdue: "已逾期",
            today: "今天",
            tomorrow: "明天",
            later: "稍后",
            noDate: "无日期",
            syncing: "正在同步…",
            offlineFormat: "离线 · %1$d 个待处理",
            tokenRejected: "Todoist 令牌被拒绝，请在设置中重新连接",
            syncFailed: "同步失败，将重试",
            connected: "已连接",
            connect: "连接",
            disconnect: "断开连接",
            tokenPlaceholder: "Todoist API 令牌",
            tokenHint: "可在 Todoist 设置 › 集成 › 开发者中找到",
            moveNote: "连接后，这台 Mac 上的本地任务将移至 Todoist。",
            waitingTitle: "等你处理",
            approve: "批准",
            withAgentsFormat: "%1$d 个在代理人处",
            goesToFormat: "转交给%1$@"
        )
        case .zhTW: return NotchTasksStrings(
            title: "任務",
            description: "寫一行，按 Return，勾選圓圈。動態島中的紙本任務清單。",
            addPlaceholder: "加入任務…",
            empty: "目前沒有事項。在上方寫一行吧。",
            overdue: "已逾期",
            today: "今天",
            tomorrow: "明天",
            later: "稍後",
            noDate: "無日期",
            syncing: "正在同步…",
            offlineFormat: "離線 · %1$d 個待處理",
            tokenRejected: "Todoist 權杖被拒，請在設定中重新連線",
            syncFailed: "同步失敗，將重試",
            connected: "已連線",
            connect: "連線",
            disconnect: "中斷連線",
            tokenPlaceholder: "Todoist API 權杖",
            tokenHint: "可在 Todoist 設定 › 整合 › 開發人員中找到",
            moveNote: "連線後，這部 Mac 上的本機任務將移至 Todoist。",
            waitingTitle: "等你處理",
            approve: "核准",
            withAgentsFormat: "%1$d 個在代理人處",
            goesToFormat: "轉交給%1$@"
        )
        case .zhHK: return NotchTasksStrings(
            title: "任務",
            description: "寫一行，按 Return，剔選圓圈。動態島入面嘅紙質任務清單。",
            addPlaceholder: "加入任務…",
            empty: "暫時冇嘢做。在上面寫一行啦。",
            overdue: "已逾期",
            today: "今日",
            tomorrow: "聽日",
            later: "稍後",
            noDate: "冇日期",
            syncing: "同步緊…",
            offlineFormat: "離線 · %1$d 個等緊",
            tokenRejected: "Todoist 權杖被拒，請喺設定重新連線",
            syncFailed: "同步失敗，會再試過",
            connected: "已連線",
            connect: "連線",
            disconnect: "斷開連線",
            tokenPlaceholder: "Todoist API 權杖",
            tokenHint: "喺 Todoist 設定 › 整合 › 開發人員搵到",
            moveNote: "連線之後，呢部 Mac 嘅本地任務會搬去 Todoist。",
            waitingTitle: "等你處理",
            approve: "批准",
            withAgentsFormat: "%1$d 個喺代理人度",
            goesToFormat: "交畀%1$@"
        )
        }
    }
}
