import BaruchNotes
import Foundation

extension NotesLanguage {
    var locale: Locale {
        let identifier = switch self {
        case .english: "en_US"
        case .hebrew: "he_IL"
        case .german: "de_DE"
        case .french: "fr_FR"
        case .spanish: "es_ES"
        case .russian: "ru_RU"
        case .portuguese: "pt_BR"
        case .japanese: "ja_JP"
        case .korean: "ko_KR"
        case .chinese: "zh_Hant_TW"
        case .simplifiedChinese: "zh_Hans_CN"
        case .italian: "it_IT"
        case .hindi: "hi_IN"
        }
        return Locale(identifier: identifier)
    }
}

/// The words around a call's notes in a file, a message or an email. They are in the call's language, which need not be the
/// interface's, so they aren't among its strings.
struct CallWords {
    let summary, liveSummary, decisions, actionItems, transcript, with, me, them, inTheRoom, notEnough, noDecisions, noActionItems, lookedUp, files: String

    init(_ language: NotesLanguage) {
        let words = Self.table[language] ?? Self.table[.english]!
        (summary, liveSummary, decisions, actionItems, transcript, with) = (words[0], words[1], words[2], words[3], words[4], words[5])
        (lookedUp, files) = (words[12], words[13])
        (me, them, inTheRoom, notEnough, noDecisions, noActionItems) = (words[6], words[7], words[8], words[9], words[10], words[11])
    }

    static let table: [NotesLanguage: [String]] = [
        .english: ["Summary", "Summary from during the call", "Decisions", "Action items", "Transcript", "With", "Me", "Them", "in the room", "Not enough was said.", "No decisions.", "No action items.", "Looked up during the call (not said on it)", "Files for the call"],
        .hebrew: ["סיכום", "סיכום מתוך השיחה", "החלטות", "משימות", "תמלול", "עם", "אני", "הם", "בחדר", "לא נאמר מספיק.", "לא התקבלו החלטות.", "אין משימות.", "נבדק במהלך השיחה (לא נאמר בה)", "קבצים לשיחה"],
        .german: ["Zusammenfassung", "Zusammenfassung aus dem laufenden Gespräch", "Entscheidungen", "Aufgaben", "Transkript", "Mit", "Ich", "Andere", "im Raum", "Es wurde nicht genug gesagt.", "Keine Entscheidungen.", "Keine Aufgaben.", "Während des Gesprächs nachgeschlagen (nicht gesagt)", "Dateien für das Gespräch"],
        .french: ["Résumé", "Résumé pris pendant l'appel", "Décisions", "Actions à mener", "Transcription", "Avec", "Moi", "Eux", "dans la pièce", "Pas assez de paroles.", "Aucune décision.", "Aucune action à mener.", "Recherché pendant l'appel (non dit)", "Fichiers pour l'appel"],
        .spanish: ["Resumen", "Resumen hecho durante la llamada", "Decisiones", "Tareas", "Transcripción", "Con", "Yo", "Ellos", "en la sala", "No se dijo lo suficiente.", "Sin decisiones.", "Sin tareas.", "Consultado durante la llamada (nadie lo dijo)", "Archivos para la llamada"],
        .russian: ["Итоги", "Итоги, записанные во время звонка", "Решения", "Задачи", "Расшифровка", "Участники", "Я", "Собеседники", "в комнате", "Сказано слишком мало.", "Решений нет.", "Задач нет.", "Найдено во время звонка (не произносилось)", "Файлы к звонку"],
        .portuguese: ["Resumo", "Resumo feito durante a chamada", "Decisões", "Tarefas", "Transcrição", "Com", "Eu", "Eles", "na sala", "Não foi dito o suficiente.", "Nenhuma decisão.", "Nenhuma tarefa.", "Pesquisado durante a chamada (não foi dito)", "Arquivos para a chamada"],
        .japanese: ["要約", "通話中の要約", "決定事項", "アクション項目", "文字起こし", "参加者", "自分", "相手", "同じ部屋", "会話が足りませんでした。", "決定事項はありません。", "アクション項目はありません。", "通話中に調べたこと（発言ではありません）", "通話用のファイル"],
        .korean: ["요약", "통화 중에 작성한 요약", "결정 사항", "할 일", "녹취록", "참석자", "나", "상대방", "같은 방", "충분한 대화가 없었습니다.", "결정 사항이 없습니다.", "할 일이 없습니다.", "통화 중에 찾아본 내용(발언 아님)", "통화용 파일"],
        .chinese: ["摘要", "通話中的摘要", "決定", "待辦事項", "逐字稿", "參與者", "我", "對方", "在場", "說的內容不夠多。", "沒有決定。", "沒有待辦事項。", "通話中查到的資料（非通話內容）", "通話用的檔案"],
        .simplifiedChinese: ["摘要", "通话中的摘要", "决定", "待办事项", "文字记录", "参与者", "我", "对方", "在场", "说的内容不够多。", "没有决定。", "没有待办事项。", "通话中查到的资料（非通话内容）", "通话用的文件"],
        .italian: ["Riepilogo", "Riepilogo scritto durante la chiamata", "Decisioni", "Attività", "Trascrizione", "Con", "Io", "Loro", "nella stanza", "Non è stato detto abbastanza.", "Nessuna decisione.", "Nessuna attività.", "Cercato durante la chiamata (non detto)", "File per la chiamata"],
        .hindi: ["सारांश", "कॉल के दौरान का सारांश", "निर्णय", "कार्य", "ट्रांसक्रिप्ट", "साथ में", "मैं", "वे", "कमरे में", "पर्याप्त बात नहीं हुई।", "कोई निर्णय नहीं।", "कोई कार्य नहीं।", "कॉल के दौरान खोजा गया (कॉल में कहा नहीं गया)", "कॉल की फ़ाइलें"],
    ]
}
