# 02. 財務データのつながり（XBRLタグから画面まで）

EDINETの原本を取得し、財務数値を保存して、グラフや指標として表示するまでの流れを説明する。

| 節 | 内容 |
|---|---|
| [全体像](#全体像-1つの科目が画面に届くまで) | 2系統の処理と、1つの科目が画面に届くまでの変換の全段階 |
| [XBRLとタクソノミの読み方](#xbrlとタクソノミの読み方) | 名前空間・コンテキスト・企業拡張タグの扱い |
| [取込](#取込-形式判定と対応表タグ--科目コード) | 形式判定と、対応表によるタグ → 科目コードの変換 |
| [保存](#保存-dbのデータモデル) | データモデルと未取得の科目の扱い |
| [チャート組み立て](#チャート組み立て-builder科目コード--チャート構造) | Builderによる科目コード → チャート構造の組み立て |
| [GraphQL API](#graphql-api) | クエリと応答の形、検索の決まり |
| [描画](#描画-チャート構造--recharts--画面) | チャート構造をrechartsで描くフロントエンド側 |
| [変更ガイド](#変更ガイド-どの層を触るか) | 変更の種類ごとに触る層とファイル |

## 全体像: 1つの科目が画面に届くまで

原本を保存する処理と、保存済みのデータを表示する処理は分かれている。

| 系統 | 動くとき | すること | DBへの書き込み |
|---|---|---|---|
| 取込系 | 毎日2:00（バッチ） | EDINETから有報を取得し、DBへ保存 | **あり（ここだけ）** |
| 参照系 | 画面アクセスのたび | DBを検索し、チャートの構造を組み立てて返す | なし（読み取り専用） |

武田薬品の流動資産を例に、原本の数値が画面へ届くまでを示す。この科目の金額は変えず、保存用の名前、表示名、割合、色を付けていく。

```mermaid
flowchart LR
    subgraph Ingest["取込系（毎日2:00のバッチ）"]
        F["EDINETから取得したXBRL内の1つのfact（タクソノミのタグ。単位: 円）<br>jpigp_cor:CurrentAssetsIFRS contextRef=CurrentYearInstant<br>値: 3090503000000"]
        D["パース後の辞書（タグ + コンテキスト → 値）<br>[jpigp_cor, CurrentAssetsIFRS, CurrentYearInstant] => 3090503000000"]
        R["financial_statement_items テーブルの1行<br>item_code: bs.current_assets / amount: 3,090,503,000,000"]
        F -->|"パース: XMLを辞書化（Xbrl::Document）"| D
        D -->|"形式の対応表で科目コードへ<br>bs.current_assets => jpigp_cor:CurrentAssetsIFRS"| R
    end
    subgraph Refer["参照系（画面アクセスのたび）"]
        S["GraphQL応答の1セグメント（借方バー内）<br>key: currentAssets / label: 流動資産 / amount: 3090503000000<br>ratio: 19.9 / colorRole: asset1"]
        C["rechartsの1行（行 = バー、列 = セグメントkey）<br>name: 借方 / currentAssets: 3090503000000"]
        V["画面: 借方バーの最上段<br>「流動資産」を総資産比19.9%の高さ・asset1の色で描画"]
        S -->|"toStackRows: バー×セグメントを行×列へ変換"| C
        C -->|"colorRoles.ts: 色の役割名 → 実際の色"| V
    end
    R -->|"Builderの対応表でラベルと色の役割を付与し、総資産比を計算<br>[currentAssets, 流動資産, bs.current_assets, asset1]<br>ratio = 3,090,503 ÷ 15,511,506 = 19.9%"| S
```

### 原本の取得・保存・表示

[① 原本取得・対象確認](#sequence-source) → [② 科目抽出・保存](#sequence-save) → **DB** → [③ 検索・表示](#sequence-display)。①②は取込時、③は閲覧時に動く。画面を開くたびにEDINETへ取りに行くわけではない。

<a id="sequence-source"></a>

#### ① 原本取得・対象確認

HTTP応答だけでなく本文のエラーも確認する。対象と確認できた原本を②へ渡す。

```mermaid
sequenceDiagram
    participant U as IngestReport（手順）
    participant E as EDINET API
    participant X as XBRLの読取
    participant S as DocumentScreening（対象確認）
    participant W as ReportWriter（保存）
    participant D as DB
    participant Y as Sentry
    U->>E: 書類IDで原本を取得
    E-->>U: ZIP またはエラー応答
    break 取得失敗
        U-->>U: 呼出元へ例外を返す
    end
    break 本文なし
        U-->>U: 更新せず終了
    end
    U->>X: 企業・会計期間・会計基準を読む
    X-->>U: 原本と識別情報
    U->>S: 識別情報と一覧の証券コード
    opt 企業の書類で、証券コードが空欄
        S->>D: 書類IDで保存済みの書類を引く（IngestReportが渡した処理で）
        D-->>S: 同じ書類IDの保存済み書類（企業を含む）
        S->>S: 企業コード・会計期間が一致すれば、その企業の証券コードを使う
    end
    S-->>U: 判定・照合と保存に使う証券コード・送る通知の種類
    alt ファンドの書類
        U->>W: 同じ書類IDの保存済みデータを比較対象から外す
        W->>D: 主の財務諸表を表示対象から外す
        Note over W,D: 科目は残し、企業情報は更新しない。②へは進まない
    else 取り込まない（証券コードを照合できない・会計基準不明・EDINETコード不正・一覧の証券コードと不一致）
        opt 会計基準不明・EDINETコード不正・一覧の証券コードと不一致
            U->>Y: 判定の通知
        end
    else 取り込む
        Note over U: 対象と確認できた場合だけ②へ
    end
```

<a id="sequence-save"></a>

#### ② 科目抽出・保存

①の原本を企業・期間・連結区分で読み分ける。保存した科目と企業公表ROEが、③の入力になる。抽出、補正、保存・点検の順に進む。

##### 抽出

```mermaid
sequenceDiagram
    participant U as IngestReport
    participant X as StatementExtractor
    participant P as ReportingPeriod
    participant A as 補正ルール
    U->>X: ①で確認した原本
    loop 連結・単体ごと
        X->>X: 形式を判定
        X->>P: 科目の期間・連結区分を指定
        P->>P: 企業・実日付・連結区分・通貨を照合
        P-->>X: 金額・開示精度
        X->>A: 全科目を取った後に、下図の順に適用
        A->>P: 補正に使う値を引く
        A-->>X: 補った・差し替えた科目
    end
    X-->>U: 区分ごとの値（StatementData）
```

`StatementData` は、区分ごとの形式・科目・金額・開示精度・公表ROEを持つ。

##### 補正

補正ルールは、同じ書類のほかの値と照合して科目を補う・差し替えるクラス。基底クラスは持たず、同じ形の `apply` を揃える。`StatementExtractor` が全科目を取った後に①〜④の順に適用する。前のルールの結果を次のルールが使うため、この順は `Ingestion::Adjustments::ALL` で固定する。

```mermaid
classDiagram
    direction LR
    class Rule["補正ルール"] {
        apply(amounts, mapping, source, consolidation)
    }
    class OpeningCash["① OpeningCash"] {
        条件：CFの期首残がなく、期末残がある
        同じ企業・連結区分の、当期の開始日より前の残高を探す
        対象は日本基準のタグ・円の残高
        期首＋当期増減＋調整額＝期末が開示精度の範囲で成り立つ
        一意に決まる期首額だけを期首残にする
    }
    class CashFlowStatementBalance["② CashFlowStatementBalance"] {
        条件：CFの期末残がある
        期末残の2番目以降の取得候補で、期末残・期首残を引く
        要約のタグは候補にしない
        CFの式が端数の範囲で成り立てば、その値にする
    }
    class RevenueCandidate["③ RevenueCandidate"] {
        条件：売上が経営指標の要約の売上と一致しない
        取得候補、差し替えのときだけ使う候補の順に試す
        要約のタグは候補にしない
        要約と一致する最初の候補を売上にする
    }
    class ZeroRevenue["④ ZeroRevenue"] {
        条件：売上も要約の売上も取れず、損益の値がある
        要約の売上の行が「－」なら、売上と要約の売上を0にする
    }
    Rule <|.. OpeningCash
    Rule <|.. CashFlowStatementBalance
    Rule <|.. RevenueCandidate
    Rule <|.. ZeroRevenue
```

当てはまらないルールは何もせず、当てはまるルールは金額の表（`amounts`）を直接更新する。`RevenueCandidate` の照合は[売上と経営指標の要約の照合](#売上と経営指標の要約の照合)、`ZeroRevenue` の条件は[取得できない科目は保存しない](#取得できない科目は保存しない)に書いている。

照合で候補が決まらない科目は欠損のままにし、他の取得できた科目は保存する。CFの補完をROE・ROAの期首残高には流用しない。

##### 保存・点検

```mermaid
sequenceDiagram
    participant U as IngestReport
    participant W as ReportWriter
    participant D as DB
    participant C as StatementInspection
    Note over U,C: 1有報で1トランザクション。失敗したら巻き戻す（送った通知は残る）
    U->>W: 区分ごとの値・証券コード
    W->>D: 書類を作成・更新
    W->>D: なくなった区分を削除
    W->>W: 保存の後に各区分に残る科目で表示対象を決める
    W->>D: 旧い表示対象を外す
    loop 連結・単体ごと（保存の直後に通知）
        alt 当期の科目がなく、保存済みの科目がある
            W->>D: 表示対象かどうかだけを保存
            W-->>U: 保存済みを残した
            U->>U: Sentryへ通知
        else それ以外
            W->>D: 科目・形式・公表ROE・表示対象を保存
            W-->>U: 保存した
            U->>C: 区分の値・表示対象か
            C-->>U: 通知の並び
            U->>U: Sentryへ通知
        end
    end
```

書類は企業と会計期間をキーに作成・更新し、旧い表示対象は新しい表示対象を立てる前に外す。当期の科目が取れなかった区分は、保存済みの科目・形式・公表ROEを残す。表示対象は、保存の後に各区分に残る科目（残した区分は保存済みの科目）で決め、残した区分にも反映する。点検は表示対象の区分だけで行い、資産合計の欠落 → 売上 → PL → BS → CF の照合の順に通知する。

<a id="sequence-display"></a>

#### ③ 検索・表示

②の保存後、利用者の検索に応じて動く。APIは読み取り専用で、チャートと指標をそれぞれ組み立てる。

```mermaid
sequenceDiagram
    participant U as Web / 拡張機能
    participant A as GraphQL（リゾルバ）
    participant L as ListFinancialReports
    participant D as DB
    participant B as Charts / Indicators / FreeCashFlowTrends
    U->>A: 証券コード・CF条件・取得範囲で問い合わせ
    A->>A: 入力とクエリの上限を検証
    A->>L: 検索条件と、FCF推移を要求されたか
    L->>D: 表示対象の書類と財務諸表を検索
    Note over D: ②で保存した科目と公表ROE。連結優先
    D-->>L: 書類と財務諸表
    L->>L: 財務諸表をDBに依存しない値（StatementData）にする
    opt FCF推移を要求された
        L->>D: 同じ企業の過去5年の財務諸表から、CFの科目を一括で読む
        D-->>L: 過去の財務諸表（PastStatement）
    end
    L->>B: チャート・指標・FCF推移を組み立て
    B-->>L: 数値と表示可否、指標の状態・出典
    L-->>A: 書類ごとの結果
    A-->>U: 要求された項目をJSONで返す
    U->>U: グラフ・指標、または表示できない理由を描画
```

①〜③を担うクラスは[処理の分担](#処理の分担)に示す。

### 形式の違いは、取込とチャートの組み立てで扱う

会計基準や開示様式の組合せを、このシステムでは「形式」と呼ぶ。形式によって原本のタグ名やグラフの内訳が異なる。この違いを取込時とチャート作成時に処理し、保存形式とフロントエンドを共通にする。

| 処理 | 役割 | 例 |
|---|---|---|
| 取込 | 異なるタグを共通の科目コードに変換する | 日本基準の `Assets` とIFRSの `AssetsIFRS` を、どちらも `bs.assets` として保存する |
| チャートの組み立て | 形式に応じた内訳・順序・色を決める | 銀行では貸出金や有価証券を使って資産の内訳を作る |
| フロントエンド | 受け取った構造を描画する | 会計基準や業種ごとの描画部品を持たない |

既存の科目コードとチャート構造で表せる形式なら、取込とチャートの組み立てを追加するだけで対応できる。

```mermaid
flowchart LR
    X["XBRLタグ<br>形式ごとに違う"] -->|変換| C["科目コード<br>形式間で共通"]
    C -->|組み立て| Chart["チャート構造<br>形式ごとに違う"]
    Chart --> F["フロントエンド<br>形式を知らない"]
```

### 処理の分担

取込（`Ingestion`）・保存（`Disclosure`）・チャート作成（`Charts`）に分け、処理の順序・トランザクション・通知はユースケース（`UseCases`）に置く。判定・抽出・点検を担うクラスは結果を値で返し、`ReportWriter` は区分ごとの保存結果をブロックへ渡す。Sentryへ通知するのは `IngestReport` だけ。

```mermaid
classDiagram
    direction LR
    class FinancialReports["Resolvers::FinancialReports"] {
        引数の検証
        FCF推移の要否
        応答の形への変換
    }
    class ListFinancialReports["UseCases::ListFinancialReports"] {
        検索と組み立ての順序
    }
    class IngestReport["UseCases::IngestReport"] {
        原本の取得から点検までの順序
        1有報のトランザクション
        Sentryへの通知
    }
    class StatementInspection["UseCases::StatementInspection"] {
        表示対象の財務諸表の点検
    }
    class IngestionNotices["UseCases::IngestionNotices"] {
        通知の文言・レベル
        fingerprint
    }
    class DocumentScreening["Ingestion::DocumentScreening"] {
        取り込むか
        使う証券コード
        送る通知の種類
    }
    class StatementExtractor["Ingestion::StatementExtractor"] {
        形式判定・抽出・補正
    }
    class Mappings["Ingestion::Mappings"] {
        形式ごとの対応表
    }
    class Adjustments["Ingestion::Adjustments"] {
        補正ルール4つ
    }
    class ReportWriter["Disclosure::ReportWriter"] {
        1有報分の書き込み
    }
    class SearchQuery["Disclosure::SearchQuery"] {
        表示対象の書類の検索
    }
    class CashFlowHistory["Disclosure::CashFlowHistory"] {
        過去5年のCFの科目
    }
    class BuilderRegistry["Charts::BuilderRegistry"] {
        形式ごとのBuilderを選ぶ
    }
    class Indicators["FinancialStatements::Indicators"] {
        ROE・ROAと内訳
    }
    class FreeCashFlowTrends["FinancialStatements::FreeCashFlowTrends"] {
        FCF推移
    }
    IngestReport --> DocumentScreening
    IngestReport --> StatementExtractor
    IngestReport --> ReportWriter
    IngestReport --> StatementInspection
    IngestReport --> IngestionNotices
    StatementExtractor --> Mappings
    StatementExtractor --> Adjustments
    StatementInspection --> Mappings : 形式が作る科目
    StatementInspection --> BuilderRegistry : チャートの検算
    StatementInspection --> IngestionNotices
    FinancialReports --> ListFinancialReports
    ListFinancialReports --> SearchQuery
    ListFinancialReports --> CashFlowHistory
    ListFinancialReports --> BuilderRegistry
    ListFinancialReports --> Indicators
    ListFinancialReports --> FreeCashFlowTrends
```

`StatementExtractor`・`Charts`・`FinancialStatements` はDBを使わず、受け取った値から結果を返す。チャートと指標は `StatementData` から、FCF推移は対象の書類（`TrendTarget`）と過去の財務諸表（`PastStatement`）から組み立てる。`Disclosure` の検索は、書類の件数によらず問い合わせの回数を一定にする。

## XBRLとタクソノミの読み方

XBRLは、科目の名前（タグ）、企業・期間・連結区分（コンテキスト）、金額などの値を組にして記録する形式。この1件分の記録をfactと呼ぶ。

### 名前空間

タグは名前空間で分類され、扱うのは次の4つ。

| 名前空間 | 内容 | タグの例 |
|---|---|---|
| `jpdei_cor` | DEI（書類情報）。会計基準・業種コード・EDINETコード・連結の有無・会計期間など書類のメタ情報 | `AccountingStandardsDEI`（会計基準） |
| `jpcrp_cor` | 有報共通の記載項目（表紙の企業名・提出日・経営指標サマリなど） | `CompanyNameCoverPage`（表紙の企業名） |
| `jppfs_cor` | **日本基準**の財務諸表本表のタグ | `Assets`（資産合計）・`NetSales`（売上高） |
| `jpigp_cor` | **IFRS**の財務諸表本表のタグ | `AssetsIFRS`（資産合計）・`RevenueIFRS`（売上収益） |

このほか企業が独自に定義する**企業拡張タグ**がある（例: `jpcrp030000-asr_E04430-000:OperatingRevenuesIFRS`。NTTが独自定義した営業収益）。パースの時点（`Xbrl::Document`）で、提出者の名前空間（`http://disclosure.edinet-fsa.go.jp/jpcrp030000/asr/…` など、様式コードで始まるもの）の要素を接頭辞 `filer_ext` で読み込む。1つの書類に入っている企業拡張タグは提出者1社分なので、会社が違っても名前はぶつからない。

企業拡張タグは企業ごとに意味の保証がなく、誤った値を拾うリスクがある。そのため、使うのはマッピング表に要素名か要素名の形（正規表現）で書いた要素だけにする。対象の科目は、売上（原本で売上の合計と確かめた[要素名の一覧](05_taxonomy_mapping.md#売上収益)）、銀行の預金（日本郵政・ゆうちょ銀行の貯金。[形式固有の内訳科目](05_taxonomy_mapping.md#形式固有の内訳科目)）、[経営指標の要約の売上](#売上と経営指標の要約の照合)（要素名が会社ごとに違うため、要素名の形で探す）。売上の一覧は、標準タグ（経営指標サマリを含む）で売上が取れないときだけ探す。NTTの収益は経営指標サマリ（`jpcrp_cor`）の標準タグから取得できる。東京海上HDの保険収益は売上の一覧に入れないため、PLだけ表示不可になる。

業種別の勘定科目のタグは、標準タグ名に業種の接尾辞が付く（`OperatingRevenueELE`=電気の営業収益、`OperatingExpensesRWY`=鉄道の営業費）。接尾辞は業種DEIコードと同じ。

### コンテキスト

同じタグでも「当期末なのか前期末なのか」「連結なのか単体なのか」で別のfactになる。たとえば同じ `jppfs_cor:Assets` タグのfactが、1つのXBRLファイルの中に次のように複数入っている。

| fact（タグ × コンテキスト） | 意味 |
|---|---|
| `Assets` × `CurrentYearInstant` | 当期末・連結の資産合計 |
| `Assets` × `Prior1YearInstant` | 前期末・連結の資産合計 |
| `Assets` × `CurrentYearInstant_NonConsolidatedMember` | 当期末・単体の資産合計 |

EDINETの標準コンテキストIDの読み方:

| コンテキストID | 意味 | `ReportingPeriod` での指定 |
|---|---|---|
| `CurrentYearInstant` | 当期末時点（BSの残高に使う） | `period: :instant` |
| `CurrentYearDuration` | 当期の期間（PL・CFの増減に使う） | `period: :duration` |
| `Prior1YearInstant` | 前期末時点（CF・ROE/ROA用の期首残高） | `period: :prior_instant` |
| 上記 + `_NonConsolidatedMember` | 単体（サフィックスなしは連結） | `consolidation: :non_consolidated`（連結は `:consolidated`） |

実際の取込ではID名だけで当期を決めない。IDが任意の名称でも同じ結果になり、標準名でも別年度や別企業の数値は使わない。

```mermaid
flowchart LR
    D["Xbrl::Document<br>XMLのfactとcontextを索引化"] --> P
    C["Xbrl::Context<br>企業・日付・ディメンションを解析"] --> P
    P["Xbrl::ReportingPeriod<br>連結／単体ごとに当期の期間を決め、<br>同じ意味のcontextからfactを選ぶ"]
    P -->|"期間・連結区分を指定した<br>金額・開示精度"| X["抽出器 StatementExtractor<br>対応表でタグ → 科目コード"]
    P -->|"当期の開始日より前の時点で、<br>企業・連結区分が一致するfactの一覧"| A["補正ルール<br>Ingestion::Adjustments::OpeningCash<br>CFの式で照合して期首残を補う"]
```

`ReportingPeriod` は当期末・当期・前期末の日付の照合を緩めず、どのタグをどう補うかを持たない。CFの期首残だけは当期の増減で裏付けられるため、過去の時点の候補を取込の補正ルールが照合する（[② 科目抽出・保存](#sequence-save)）。

IFRS採用企業でも、単体財務諸表は日本基準の `jppfs_cor` + `_NonConsolidatedMember` でタグ付けされる。このため単体は常に日本基準として処理する。

## 取込: 形式判定と対応表（タグ → 科目コード）

原本の会計基準と開示様式を確認し、対応するタグから数値を取り出す。

### 形式判定

形式によって、タグと科目コードの対応表（`Ingestion::Mappings`）と、チャートを作る処理（Builder）を選ぶ。

```mermaid
flowchart TB
    Start{"会計基準はどれか<br>（DEIタグ AccountingStandardsDEI）"} -->|Japan GAAP| Ind{"業種コードはどれか<br>（複数なら先頭）"}
    Start -->|IFRS| Tag{"流動資産タグ<br>CurrentAssetsIFRS があるか"}
    Start -->|US GAAP| UsSum["usgaap_summary"]
    Ind -->|"bnk（銀行）/ ins（保険）"| FinTag{"流動資産タグ<br>CurrentAssets があるか"}
    Ind -->|"それ以外（なし / cte / 建設・鉄道・電気・証券 等）"| General["jgaap_general"]
    FinTag -->|"ない（金融機関の様式）"| Fin["jgaap_bank / jgaap_insurance<br>（銀行と保険を並べる会社は、経常収益のタグがある業種）"]
    FinTag -->|"ある（持株会社の単体など）"| General
    Tag -->|ある| Cls["ifrs_classified"]
    Tag -->|"ない"| AssetsTag{"資産合計タグ<br>AssetsIFRS があるか"}
    AssetsTag -->|ある| Liq["ifrs_liquidity"]
    AssetsTag -->|"ない（詳細タグ義務化前の有報）"| Sum["ifrs_summary"]
```

業種コードだけでなく、原本にあるタグで様式を確かめる。銀行・保険の持株会社でも、単体は一般様式の場合がある。古いIFRS書類に本表の詳細タグがない場合は、経営指標の一覧から取得する。米国基準は本表の科目が企業拡張タグだけなので、経営指標の一覧からCFと財務指標に使う数値だけを取得し、BS・PLは説明文を返す。

### 形式間で共通の科目コード

科目コードは、会計基準が違っても同じ意味の数値を扱うための名前。`bs.assets` は総資産、`pl.revenue` は売上高を表す。定義は科目カタログ `app/lib/financial_statements/item_catalog.rb` に、1科目1行で書いている。

| 1行に書くこと | 内容 | 例 |
|---|---|---|
| 期間 | `instant`（当期末の残高）か `duration`（当期の増減）。抽出はこの期間で値を引く（対応表には期間を書かない） | `bs.assets` は `instant`、`pl.revenue` は `duration` |
| 期首の科目 | `opening`。`of:` の科目の、同じ有報の前期末の残高を、期首の科目として保存する。対応表には書かず、`of:` の科目の取得式で前期末の値を引く | `bs.assets_begin` は `bs.assets` の前期末 |
| 意味 | 科目の意味と、形式ごとの違い | `bs.cash_and_equivalents` は現金及び現金同等物（銀行は「現金預け金」、保険は「現金及び預貯金」） |

形式名（`jgaap_general` など）の一覧は `app/lib/financial_statements/formats.rb` にある。

### タグから科目コードへの変換

形式ごとに、科目コードと原本のタグの対応表（`app/services/ingestion/mappings/`）がある。抽出器 `Ingestion::StatementExtractor` は、対応表のすべての科目を評価してから、補正ルールを適用する。

```mermaid
flowchart LR
    CAT["科目カタログ ItemCatalog<br>科目ごとの期間・期首の科目"] -->|"期間"| MAP
    subgraph MAP["形式の対応表 Mappings::Mapping"]
        SH["共有する部品 Mappings::Section<br>JgaapCashFlow・IfrsProfitLoss など"]
        OWN["形式に固有の部品"]
    end
    MAP -->|"科目・期間・取得式"| EXT["抽出器 StatementExtractor"]
    EXT --> ADJ["補正ルール"]
```

| 決まり | 内容 |
|---|---|
| 組み立て方 | 形式の間で共有する部品と、その形式に固有の部品を組み合わせる（`Mapping.define(形式, 共有する部品, …) do … end`。ブロックの中が形式に固有の部品）。同じ科目を2つの部品に書くと、読込時に例外になる |
| 期間と期首の科目 | 対応表には書かず、[科目カタログ](#形式間で共通の科目コード)から決まる |
| 形式との対応 | `Ingestion::Mappings.for(形式)`。`unsupported` には対応表がなく、科目を取らない |

| 部品 | 科目 | jgaap_general | jgaap_bank | jgaap_insurance | ifrs_classified | ifrs_liquidity | ifrs_summary | usgaap_summary |
|---|---|---|---|---|---|---|---|---|
| `JgaapEquity` | 自己資本 | ○ | ○ | ○ | | | | |
| `JgaapCashFlow` | CFの期末残と、CF計算書の7行 | ○ | ○ | ○ | | | | |
| `IfrsProfitLoss` | 損益計算書（要約の売上を除く） | | | | ○ | ○ | | |
| `IfrsCashFlow` | CFの期末残と、CF計算書の4行 | | | | ○ | ○ | | |
| `IfrsSummaryRevenue` | 経営指標の要約の売上 | | | | ○ | ○ | ○ | |
| 形式に固有の部品 | 上にない科目 | ○ | ○ | ○ | ○ | ○ | ○ | ○ |

公表ROEは、形式でなく区分の会計基準でタグを選ぶため、形式の対応表に含めず、部品 `Mappings::DisclosedRoe` に置く。対応する形式がない区分でも取る。

企業・業種でタグ名が異なるため、取得するタグは次の書き方で指定する。書き方ごとに取得式（`app/services/ingestion/expressions/` の1クラス）があり、金額と開示精度を組で返す。

| 記法 | 意味 | 例 |
|---|---|---|
| `"jppfs_cor:NetSales"` | 単一タグ | 売上高 |
| `[ "…:A", "…:B", … ]` | フォールバック（先頭から順に探し、最初に取れた値を採用） | 売上高（営業収益・完成工事高などのゆれ） |
| `sum("…:A", "…:B")` | 合算（存在するタグだけを足す。1つも無ければ「開示なし」） | 合計タグを持たず事業区分別に開示する鉄道単体・電気通信・海運の営業収益 |
| `sum("…:A", "…:B", distinct_amounts: true)` | 合算。ただし同じ金額のタグは1回だけ数える | 一般事業会社の売上高+営業収入（下表の5） |
| `sum("…:A", "…:B", all_present: true)` | 合算。ただしすべてのタグに値があるときだけ足す（1つでもなければ取らない） | 売上高の下に営業収入の内訳を並べる会社の、売上高と内訳の合計（下の `replacements:` に書く） |
| `max("…:A", sum("…:B", "…:C"))` | 最大値（総額の候補が複数併記されるとき、最も大きい値を総額として採る。内訳は総額を超えないため） | 一般事業会社の売上高: 営業収益 と 売上高+営業収入 のどちらが総額かは企業のタグ付けで揺れる（下記） |
| `"filer_ext:BusinessRevenues"` | 企業拡張タグのうち、原本で意味を確かめた要素名 | 売上を企業拡張タグだけで開示する会社の売上 |
| `filer_ext(/…SummaryOfBusinessResults\z/)` | 企業拡張タグのうち、要素名が正規表現に合うもの。合う要素の金額か精度が食い違えば取らない | 経営指標の要約の売上（要素名が会社ごとに違う） |
| `ratio("…:RateOfReturnOnEquitySummaryOfBusinessResults")` | 比率。値の文字列を数値にし、有限の値だけを採る（空・不正・非有限の値は取らない） | 企業公表ROE（部品 `Mappings::DisclosedRoe` が会計基準ごとのタグで読み、科目コードでなく財務諸表の公表ROEに保存する） |
| `item "pl.revenue", [ … ], replacements: [ … ]` | 差し替えのときだけ使う候補。通常の取得では使わず、[経営指標の要約と照合](#売上と経営指標の要約の照合)して売上を差し替えるときに、通常の取得候補の後に試す | 売上高と、その下に並ぶ営業収入の内訳の合計（売上高がある会社は通常の取得候補で売上が取れる） |

`max` が要るのは、制度上は「営業収益 = 売上高 + 営業収入」なのに、どのタグをどう付けるかが企業ごとに揺れるため。「先に見つかった方を採る」だけでは下表の2・3で総額を取り損ねるが、内訳は総額を超えないので「大きい方」ならどのパターンでも総額になる。

| 企業のタグ付けパターン | 実例 | maxが採る値 |
|---|---|---|
| 1. 営業収益を総額として3タグとも付ける（小売など） | イオン: 営業収益 10,715,342 / 売上高 9,355,439 / 営業収入 1,359,903（百万円） | どちらでも同じ（総額） |
| 2. 総額タグを付けず売上高と営業収入だけ付ける | バローHD連結: 売上高 896,199 + 営業収入 27,914（サマリは924,114。開示時の丸めによる差がある） | 売上高+営業収入 |
| 3. 売上高が総額で、営業収益は一部の事業にだけ付ける | メルディアDC連結: 売上高 35,745,038 / 営業収益 2,389,993（千円） | 売上高+営業収入 |
| 4. 営業収入だけを開示する（持株会社の単体） | gooddaysHD単体: 営業収入 585,960 | 営業収入 |
| 5. 売上高と営業収入の両方に同じ総額を付ける | 大運単体: 売上高 9,211,685 / 営業収入 9,211,685（千円） | 売上高（同じ金額は足さない） |

#### 内訳から合計を求める場合

原本に合計額のタグがなく、事業別の内訳だけがある場合は、その内訳を合算する。

```mermaid
flowchart LR
    subgraph normal["一般事業会社の売上高（合計タグがある）"]
        N["jppfs_cor:NetSales<br>2,089,091"] -->|取得| R1["pl.revenue<br>2,089,091"]
    end
    subgraph rwy["鉄道・単体の営業収益（合計タグがない）"]
        A["OperatingRevenueRailwayRWY<br>鉄道事業 2,020,442"] --> S(("sum"))
        B["OperatingRevenueRelatedRWY<br>関連事業 205,293"] --> S
        S -->|足す| R2["pl.revenue<br>2,225,735"]
    end
```

| 数値の扱い | 内容 | 例・理由 |
|---|---|---|
| 開示された合計額を優先する | 合計額を取得できれば、その値を使う | 企業が示した合計を、こちらで計算し直さない |
| 合計がなければ、その内訳を足す | 開示様式で「内訳の合計が求める金額になる」と分かる項目だけを足す | 鉄道事業の収益と関連事業の収益を足して、全社の営業収益を求める |
| 費用と利益から収益を逆算しない | 営業収益がなくても、「営業費＋営業利益」で埋めない | 収益の内訳を足すことと、別の数値から収益を求めることは区別する |

## 保存: DBのデータモデル

書類や企業情報は、次のように保存する。

| 業務上の事実 | データモデルへの反映 |
|---|---|
| 訂正有報には元の有報と異なる書類IDが付く | 企業と会計期間で同じ決算の書類を識別する |
| 企業は社名を変えるが、過去の有報は提出当時の名前で読みたい | 現在の企業名と提出時点の企業名を分ける |
| IFRS企業でも単体財務諸表は日本基準でタグ付けされる | 会計基準・表示形式を「有報」でなく「財務諸表」の属性にする。有報1通の中に `ifrs_classified`（連結）と `jgaap_general`（単体）が同居する |

```mermaid
erDiagram
    companies ||--o{ reports : "1社に複数の有報"
    reports ||--o{ financial_statements : "連結・単体で最大2つ"
    financial_statements ||--o{ financial_statement_items : "科目ごとに1行"

    companies {
        string edinet_code "自然キー（不変）"
        string stock_code "証券コード（5桁）"
        string company_japanese_name "最新の社名"
    }
    reports {
        string edinet_document_id "書類ID（訂正有報で上書きされる）"
        date fiscal_year_start_date "会計期間（自然キーの一部）"
        date fiscal_year_end_date "会計期間（自然キーの一部）"
        date filing_date "提出日"
        int accounting_standard "有報全体の会計基準"
        string company_name_ja "提出時点の社名"
    }
    financial_statements {
        int consolidation_type "連結/単体"
        int accounting_standard "財務諸表ごとの会計基準（有報と異なり得る）"
        string presentation_format "形式（jgaap_general等）"
        bool is_primary "表示に使う方（連結優先）"
    }
    financial_statement_items {
        string item_code "科目コード（bs.assets等）"
        bigint amount "金額（円）"
    }
```

### 企業名は2箇所に持つ

| 置き場所 | 内容 | 更新するのは |
|---|---|---|
| `companies.company_japanese_name` | 最新の企業名 | その企業の**最新会計期**の有報を取り込んだときだけ（過去年度の取込では巻き戻さない） |
| `reports.company_name_ja` | 提出時点の企業名 | その有報を取り込むたび（訂正有報も上書き） |

実例（NTT。2025年に日本電信電話から社名変更）: 2024年3月期の有報は「日本電信電話株式会社」のまま表示され、2026年3月期は「NTT株式会社（旧会社名 日本電信電話株式会社）」という提出書類の表記で表示される。マスタは最新名だけを持つ。

最新会計期かは、その企業の有報のうち会計期間の終わりが一番遅いかで判定する。表示から外した書類（主たる財務諸表がない有報。企業の有報として誤って取り込んだファンドの書類など）は判定に使わない。企業マスタの証券コードも同じ条件で更新する。

### 取得できない科目は保存しない

取得できた科目は、0円も含めて保存する。未開示や不正な数値などで取得できない科目は、行を作らず、0やNULLで埋めない。これにより「0円」と「値を取得できない状態」を区別する。

表で「－」の行（XBRLでは値のないタグ）も、取得できない科目として扱う。例外は売上で、次の3つをすべて満たすときだけ、売上0と確かめられたとして `pl.revenue` と `pl.summary_revenue` に0を保存する。

| 条件 | 理由 |
|---|---|
| 損益計算書の売上の取得候補のどれからも売上が取れない（行が「－」か、行そのものがない） | 当期・前期とも売上がない会社は、損益計算書に売上の行を載せない（窪田製薬ホールディングス 2019年12月期） |
| 経営指標の要約の売上が「－」 | 要約に売上の行がないか値があるときは、売上が一覧にない要素名で開示されているおそれがある（東京海上ホールディングスは要約に売上の行がない） |
| 損益の値（営業利益・税引前利益・当期純利益のどれか）がある | 連結初年度で連結の損益計算書を作っていない書類は、売上を含むすべての行が「－」になる |

経営指標の要約だけで作る形式（`ifrs_summary`）は、損益計算書で売上がないことを確かめられないため、売上0にしない。

保存された行の実例（武田薬品・IFRS連結。単位: 円）:

| item_code | amount | 由来 |
|---|---|---|
| bs.assets | 15,511,506,000,000 | `jpigp_cor:AssetsIFRS` |
| bs.goodwill_and_intangibles | 9,228,358,000,000 | のれん+無形の2タグを対応表の `sum` で合算 |
| pl.profit_before_tax | -142,355,000,000 | 赤字は負の値のまま保存 |

`pl.gross_profit` の行は存在しない（武田は売上総利益を開示していないため）。

再取込には時間がかかるため、現在のチャートで使わない科目も、指標計算などに使えるよう保存している。

### 金額の開示精度

原本が百万円単位などで丸められていることを考慮し、金額と一緒に端数差の上限（`rounding_error`）を保存する。精度不明はNULL、丸めなしは0。合算した科目では上限も足し、精度不明の値があれば合計の精度も不明とする。

金額どうしが一致するかは、取込でもチャート組み立てでも `FinancialStatements::RoundingRange` で判定する。

| 条件 | 判定 |
|---|---|
| 式の左辺と右辺の差が0 | 一致 |
| 差が、式に使ったすべての金額の端数の上限の合計未満 | 一致 |
| 差があり、精度不明の金額を含む | 不一致 |

例えばディー・エヌ・エーの2019年3月期は、収益124,116−売上原価56,206＝67,910百万円で、売上総利益67,909百万円との差は1百万円。3つの金額の端数の上限の合計は3百万円なので一致とみなす。

### 売上と経営指標の要約の照合

売上のタグに、合計ではなく内訳だけが付いた書類がある。スリー・ディー・マトリックスの2017年4月期は、標準タグの売上高 `NetSales` が製品売上高（107,127千円）だけで、合計の事業収益（615,852千円）は企業拡張タグに付いている。売上が内訳だと、売上高純利益率などの指標が実際と違ってしまう。

そこで、経営指標の要約（主要な経営指標等の推移）の売上を `pl.summary_revenue` に保存し、`FinancialStatements::RevenueVerification` で売上と照合する。売上が要約と一致しないときは、取込のときに売上の取得候補（`pl.revenue` のフォールバックの各候補）と、差し替えのときだけ使う候補（対応表の `replacements:`）をこの順に照合し、要約と一致する最初の候補を売上にする（補正ルール `Adjustments::RevenueCandidate`）。要約の値そのものを売上にすると照合にならないため、要約のタグ（`jpcrp_cor`）は候補にしない。どの候補も一致しなければ値を変えず、取込時に[Sentryに警告](04_development_operations.md#日次バッチの監視とリカバリ)を送る。

| 結果 | 条件 | 例 |
|---|---|---|
| 一致 | 売上と要約の売上が[開示精度](#金額の開示精度)の範囲で一致する | ミニストップ単体: 売上（売上高＋営業収入）70,624百万円、要約の営業総収入70,625百万円 |
| 一致 | 売上から本表の営業収入（`pl.non_sales_operating_revenue`）を除いた額が要約の売上と一致する。要約に売上高だけを載せる会社のため | ベルク: 売上300,267−営業収入3,248＝要約の売上高297,019百万円<br>アークランズ 2026年2月期: 営業収入の小計の行がないため、営業収益357,076−売上高341,051＝16,025百万円を営業収入とする |
| 候補に差し替えて一致 | 売上は一致しないが、ほかの取得候補が要約の売上と一致する | スリー・ディー・マトリックス 2017年4月期: 売上高（製品売上高）107,127千円を、企業拡張タグの事業収益615,852千円に差し替える |
| 不一致 | 上のどれでもない | — |
| 売上なし | 要約に売上があるのに、損益計算書の売上が取れない | 売上を一覧にない企業拡張タグで開示する会社 |
| 照合できない | 要約に売上がない | 銀行・保険（売上を保存しない） |

要約の売上の候補は[タグ対応表](05_taxonomy_mapping.md#売上収益)に載せている。標準タグがなければ、要素名が `…Revenue(s)SummaryOfBusinessResults` などの形の企業拡張タグを使う。差し替えは連結・単体のどちらにも行い、警告は画面に出す財務諸表（連結があれば連結）だけで送る。

## チャート組み立て: Builder（科目コード → チャート構造）

Builderは、保存した科目からグラフの項目・順序・色・割合を決める。

### チャート構造

WebとChrome拡張には、BS・PL用とCF用のチャートデータと、過去5年のFCF推移を返す。

| データ | 対象 | 内容 |
|---|---|---|
| `StackChart` | BS・PL | 棒の一覧（`bars`）と、各棒を構成する項目（`segments`） |
| `WaterfallChart` | CF | 期首残高、営業・投資・財務の増減、期末残高の5項目（`steps`） |
| `FreeCashFlowTrend` | FCF推移 | 対象期を含む5年の、各年の営業CF・投資CF・FCF（`points`）。値がない年は `amount` が null。年によって連結と単体が切り替わるときは、年ごとの連結区分を `note` に書く |

BS・PL・CFの各項目には表示名・金額・色の役割を付ける。BS・PLには割合も付け、棒の高さには金額の絶対値、金額表示には元の符号付きの値を使う。

表示できない場合は `renderable: false` と説明文 `note` を返す。

### Builderの基底クラスと部品

形式とBuilderの割り当ては `Charts::BuilderRegistry` の表にあり、キーは `FinancialStatements::Formats` の形式名。BSは1形式1クラス、PLは骨格が同じ形式どうし（銀行と保険、IFRSの3形式）で1クラスを共有し、CFは全形式で `CashFlow` を使う。

各Builderは最小の基底クラス `Charts::Builders::Base` を継承し、組み立ての補助は部品として呼ぶ。補助の一部だけを使うBuilderが、使わない組み立てや照合まで受け継がないようにするため。`mismatch` は、描いたグラフが科目どうしの式を端数の範囲で満たさないときに式の金額を返し、取込の点検（`StatementInspection`）が警告に使う。

```mermaid
classDiagram
    direction LR
    class Base {
        金額の表（Amounts）
        mismatch() nil
        no_data_note()
    }
    class BsTwoSided["BSの5形式"] {
        BsJgaapGeneral
        BsJgaapBank
        BsJgaapInsurance
        BsIfrsClassified
        BsIfrsLiquidity
        mismatch() TwoSidedChartの照合の結果
    }
    class PlChecked["照合するPL"] {
        PlJgaapGeneral
        PlIfrs
        mismatch() 描き方に合わせた式
    }
    class CashFlow {
        mismatch() CashFlowVerificationの式
    }
    class PlJgaapFinancialInstitution
    class NoteOnly["説明文だけを返す"] {
        BsIfrsSummary
        BsUsgaapSummary
        PlUsgaapSummary
    }
    class TwoSidedChart {
        貸借2本の組み立てと照合
    }
    class Segments {
        項目と比率
    }
    class Tolerance {
        許容差と端数の判定
    }
    Base <|-- BsTwoSided
    Base <|-- PlChecked
    Base <|-- CashFlow
    Base <|-- PlJgaapFinancialInstitution
    Base <|-- NoteOnly
    BsTwoSided ..> TwoSidedChart
    PlChecked ..> Segments
    PlChecked ..> Tolerance
    PlJgaapFinancialInstitution ..> Segments
    TwoSidedChart ..> Segments
    TwoSidedChart ..> Tolerance
```

`BsJgaapGeneral` は、固定資産の内訳を描くかの判定にも `Tolerance` を使う。照合する式は、IFRSのPLは[赤字と差額の表示](#赤字と差額の表示武田薬品のpl)の表に、日本基準のPLは[業種による費用の違い](#業種による費用の違い日本基準のpl)に、BS・CFは[表示前の確認](#表示前の確認)にある。

### 赤字と差額の表示：武田薬品のPL

計算に使う保存済みの科目（単位: 百万円）:

| 科目コード | 金額 |
|---|---|
| pl.revenue | 4,505,720 |
| pl.cost_of_sales | 1,571,588 |
| pl.sga | 1,084,215 |
| pl.profit_before_tax | -142,355 |

開示されている費用だけでは貸借が合わないため、残りを差額として描く。差額は、収益・税引前利益・表示した費用が実際の値なら、損益計算書の残りの行（その他の収益・費用、金融収益・費用、持分法による投資損益など）の合計と一致する。

```
差額 = 税引前利益 - (収益 - 表示した費用) = -1,992,272 → 負なので費用側へ
```

| バー | セグメント | ratio |
|---|---|---|
| 借方 | 売上原価 / 販管費 / その他の費用（純額） | 34.8% / 24.0% / -44.2% |
| 貸方 | 収益 / 税引前損失 | 100% / -3.1% |

差額の名前は、有報で一般的な言葉を使い、積まれる側で分ける。売上原価・販管費のタグが取れない会社では通常の費用がすべて差額に入るため、「その他」と書くと一部の費用だけに見えてしまう。

| 場合 | 名前 | 例 |
|---|---|---|
| 表示した費用があり、差額が費用側 | その他の費用（純額） | 武田薬品 2026年3月期（上の表） |
| 表示した費用がなく、差額が費用側 | 費用（純額） | HOYA 2026年3月期（6,201億円） |
| 差額が収益側 | その他の収益（純額） | KDDI 2025年3月期（110億円） |

差額があるため借方と貸方の合計は常に一致し、赤字（税引前損失）は貸方に積んで高さを揃える。

| 場面 | 描き方 | 理由・例 |
|---|---|---|
| 積む費用 | 売上原価・販管費。どちらもなければ営業費用 | 両方を併記する会社では、営業費用はその合計（同額か、符号だけが逆）。一緒に積むと費用を二重に数え、実在しない大きな差額が出る |
| 営業費用の絶対値が売上原価＋販管費と一致しない | そのまま描き、取込時に[Sentryへ警告](04_development_operations.md#日次バッチの監視とリカバリ)する。積まなかった営業費用に原価・販管費以外の費用が含まれ、差額に入っている | トヨタ自動車 2026年3月期（営業費用に金融事業の金融費用を含む）、Jトラスト 2020年12月期（営業費用と販管費が別の行） |
| 売上原価が標準タグでない | 差額で求めず、差額に含めたまま描く | 三井物産など |
| 費用のタグが負の値 | 売上原価が負で、収益−売上原価の絶対値が売上総利益と[開示精度](#金額の開示精度)の範囲で一致するときだけ、符号の誤りとみなして正の値で描く。確かめられなければ描かない | — |
| [売上0](#取得できない科目は保存しない) | 費用の合計が営業損失と一致するときだけ、借方に費用、貸方に営業損失を積む。比率の分母は営業損失。費用は売上原価・販管費・研究開発費・一般管理費（どれもなければ営業費用） | 研究開発費・一般管理費は、ほかの費用と重ねてタグを付ける会社があるため、売上0のときだけ使う。窪田製薬ホールディングス 2021年12月期は、営業損失にその他の営業収益が含まれて一致しないため描かない |

### 必要な科目がない場合：東京海上のPL

東京海上の対象書類は、収益が企業独自のタグでしか開示されていない。PLには表示できない理由を示し、取得できたBS・CFは表示する。

### 業種による費用の違い：日本基準のPL

`jgaap_general` のPLは、業種によって費用の科目の組合せが違う。開示された科目だけを積み、費用を差額で求めない。次の構成を、下の図の手順で試す。

| 順 | 構成 | 当てはまる業種 | この順に置く理由 |
|---|---|---|---|
| 1 | 売上原価・金融費用・販管費（あるものだけ） | 一般事業会社（原価+販管費）、証券（金融費用+販管費）、原価と販管費の内訳を営業費用と併記する鉄道連結など | 内訳と一括を併記する企業で、情報量が多い内訳を捨てないため先頭 |
| 2 | 営業費用（一括） | 電気・特定金融・信販・投資業など、原価と販管費に分けず一括開示する業種 | 営業費用が原価を含む合計の業種で原価を二重に積まないため、3より先 |
| 3 | 売上原価 + 営業費用（原価控除後） | 商品先物取引業（営業収益−売上原価=営業総利益、−営業費用=営業利益） | — |
| 4 | 営業費用（原価に当たる費用） + 販管費。両方の科目があるときだけ | 原価に当たる費用を「営業費用」として開示し、別に販管費を並べる会社（燦ホールディングス） | 営業費用が販管費を含む合計の会社で販管費を二重に数えないため、2より後。1割以内のずれでは使わない |

```mermaid
flowchart TD
    R{"売上"} -->|ある| A{"構成1〜4で<br>費用＋営業利益＝売上<br>（開示精度の範囲）"}
    A -->|最初に一致した構成| D1["描く"]
    A -->|どれも一致しない| B{"構成1〜3で<br>売上との差が1割以内"}
    B -->|最初に収まった構成| D2["描き、取込時に<br>Sentryへ警告"]
    B -->|どれも収まらない| N["描かない"]
    R -->|"0（行が「－」かない）"| Z{"構成1〜4で<br>費用＝営業損失"}
    Z -->|一致した構成| D3["借方に費用、貸方に営業損失<br>比率の分母は営業損失"]
    Z -->|どれも一致しない| N
```

| 例 | 使う構成 | 理由 |
|---|---|---|
| 特定金融 | 2 | 原価が営業費用の内訳として併記され、1（内訳だけ）では左右が合わない |
| 信販会社（ジャックスなど） | 2 | 1（販管費だけ）でも1割以内に収まるが、2（販管費と金融費用を含む営業費用）で左右が一致する |

警告への対応は[日次バッチの監視とリカバリ](04_development_operations.md#日次バッチの監視とリカバリ)に書いている。

### BSの内訳

| 対象 | 描き方 |
|---|---|
| 銀行・保険 | 内訳の科目が多く全部は描けないため、主要科目だけタグで取り、「その他資産」「その他負債」は合計との差額で求める。主要科目は、銀行が現金預け金・貸出金・有価証券・預金、保険が現金及び預貯金・有価証券・貸付金・保険契約準備金 |
| 日本基準・一般の固定資産 | 有形・無形・投資その他の3分類の合計が、固定資産と1割以内で合うときだけ内訳で描く。業種別の様式で3分類を持たない業種（電気・鉄道・電気通信の単体など）は、固定資産合計の1段で描く |
| 日本基準・一般の繰延資産 | 開示する会社は、借方の最後に積む |

### 表示前の確認

誤ったグラフを出すより、描かない方を選ぶ。描いたうえで式が合わないものは、取込のときにSentryへ警告する。

| 対象 | 描かない条件 | 描いて警告する条件 |
|---|---|---|
| BS・PL共通 | 借方合計と貸方合計の差が1割を超える。必須科目が欠けている | — |
| 日本基準のPL | — | 費用＋営業利益が売上と端数を超えてずれる（[業種による費用の違い](#業種による費用の違い日本基準のpl)） |
| IFRSのPL | — | 積まなかった営業費用が売上原価＋販管費と一致しない（[赤字と差額の表示](#赤字と差額の表示武田薬品のpl)） |
| BS | — | 借方の科目の合計＝資産合計、資産合計＝負債合計＋純資産合計 が端数の範囲で成り立たない |
| 銀行のBS | 預金がない（「預金0%の銀行」を出さない）。預金が負債合計を超える（その他負債を「負債合計−預金」で求めるため、預金の誤りに左右の高さでは気づけない） | 同上 |
| 保険のBS | 保険契約準備金がない | 同上 |
| CF（FCF推移も同じ） | 期首残・営業・投資・財務・期末残の5点が揃わない。ただし「－」の項目は、0とみなして 期首残＋各CF＋換算差額など＝期末残 が端数の範囲で成り立てば0で描く。期末残がなければ描かない | 期末残があるのに、同じ式が成り立たない。経営指標の要約だけで作る形式は、要約に換算差額などの行がないため照合しない |

- 資産合計が0の会社（統合の準備会社など）は、負債＋純資産がほぼ0（負債の1割以内）のときだけ、借方に何も積まず、負債を比率の分母にして描く
- 比率はBigDecimalで計算し、小数1桁に切り捨てる（「19.900000000000002%」や合計100%超を防ぐ）

## ROE・ROAの組み立て

保存した財務数値からサーバ側で指標を計算し、画面はその結果を表示する。

| 段階 | 処理 |
|---|---|
| データを揃える | 同じ有報・連結区分の純利益、売上高、期首・期末の総資産と自己資本を使う。純利益は、連結なら親会社株主に帰属する当期純利益、単体なら当期純利益 |
| 指標を計算する | `FinancialStatements::Indicators` が、表示する財務諸表の値（`StatementData`）から、ROE・ROAとその内訳を、それぞれに必要なデータで計算する。グラフ用の比率や丸めた値は使わない |
| 結果を画面へ渡す | 数値に加え、計算できたか、企業公表値かを伝える。画面側で再計算しない |

ROEは計算値を優先し、データ不足の場合に限って同じ決算の企業公表値を使う。計算できない指標があっても、他の指標は表示する。

計算式と表示の意味は [Webガイド](https://investee.info/guide) にまとめている。

## GraphQL API

`POST /graphql` の `financialReports` に検索条件と取得件数を渡すと、画面側が指定した項目（企業情報・チャート・指標）をJSONで返す。

```graphql
query {
  financialReports(limit: 30, offset: 0,
                   stockCodes: ["4502"],          # 4桁。5桁化はバックエンドの責務
                   operatingCfSign: POSITIVE) {   # CFパターン絞り込み
    companyName
    accountingStandard      # 会計基準の表示用
    balanceSheet { renderable note bars { label segments { key label amount signedAmount ratio colorRole } } }
    cashFlow     { renderable note steps { key label amount kind colorRole } }
  }
}
```

| 項目 | 扱い |
|---|---|
| 金額 | 独自スカラ `Money` で、JSONの数値のまま返す。標準のBigIntは文字列になり、Web・Chrome拡張の両方で変換が要るため。最大級の総資産400兆円（4×10^14）も、JavaScriptの安全整数（約9×10^15）に収まる |
| 並び順 | 保存した提出日の新しい順 |
| CFパターンの絞り込み | 表示対象（連結優先）の財務諸表の、科目の符号で判定する |

## 描画: チャート構造 → recharts → 画面

BS・PL・CF・フリーCFは、Chrome拡張と共有する `shared/financialCharts/` で描く。項目の順序・色の役割・高さはAPIが決め、画面は[全体像](#全体像-1つの科目が画面に届くまで)の変換をして描くだけ。

| 部品 | 描き方 |
|---|---|
| `StackedBarChart`（BS・PL） | `toStackRows` で、APIの `bars × segments` をrechartsの「行＝バー、列＝セグメントのkey」の表に変える。あるバーにないkeyの列は空になり、その行には描かれない。Y軸を反転して上から積む。`spacer`（債務超過の高さ合わせ）はツールチップに出さない |
| `WaterfallChart`（CF） | rechartsにウォーターフォールの部品がないため、各ステップを透明な棒と金額の棒の2段で積む。期首残・期末残（`kind: "balance"`）は0から描く（為替の影響などで、期首＋増減が期末と一致しないことがあるため）。営業・投資・財務（`"flow"`）は直前の累積から増減分だけ描く |
| `colorRoles.ts` | APIの色の役割（`asset1`・`profit`、CFの増加 `cashIncrease`＝青系・減少 `cashDecrease`＝赤系など）を色に変える。未定義の役割はグレーで描き、開発者向けに警告する |
| `ChartUnavailable` | `renderable: false` のとき、チャートと同じ大きさの枠に `note`（なければ既定の文言）を出す。カルーセルの高さを変えないため |
| `deferred`（各グラフの指定） | `true` の間は、グラフと同じ大きさの枠だけを置いて描かない。Webの一覧は、見えているカードを先に描き、ほかのカードを1枚ずつ描くために使う。全カードのグラフを一度に描くと、一覧を開いたときや追加で読み込んだときに画面が止まるため |
| 金額の表示（`formatAmount`） | ツールチップは符号付きの `signedAmount` を使う（棒の高さの `amount` は絶対値）。百万円単位で、百万円未満を切り捨てる。百万円未満の値だけ千円単位で出す（千円単位で開示する小規模企業の科目を「0百万円」にしないため）。CFは単位「百万円」をグラフの外に置き、棒の上の数値も百万円単位で出す |

## 変更ガイド: どの層を触るか

| 変更 | 変更するファイル |
|---|---|
| 取得するタグ・優先順位 | その科目を持つ対応表の部品（`app/services/ingestion/mappings/` の共有する部品か、形式の対応表のブロック） |
| 差し替えのときだけ使う候補 | その科目の `replacements:` |
| 新しい科目 | `item_catalog.rb`（期間。期首の科目は `opening` と `of:`）と、対応表の部品（期首の科目は書かない）。表示にも使うならBuilder |
| 一般様式の業種 | `Mappings::JgaapGeneral`（自己資本・CFは共有する部品） |
| 取得の書き方 | `app/services/ingestion/expressions/` に `evaluate`・`amount`・`blank?` を持つクラスを足し、`Ingestion::Expressions` に登録する |
| 補正ルール | `app/services/ingestion/adjustments/` に `apply` を持つクラスを足し、`Adjustments::ALL` の適用順の位置に加える |
| 構成の違う形式 | 対応表（`mappings/` と `Mappings::ALL`）・Builder・`formats.rb`・形式判定・Builderの登録表 |
| 色の役割 | バックエンド・Webの `colorRoles.ts`・Chrome拡張を同時に |

タグを変えたら、原本の数値で確かめ、[タグ対応表](05_taxonomy_mapping.md)も更新する。対応表は次のspecで確かめる。

| spec | 確かめること |
|---|---|
| `mappings_spec.rb` | 対応表の科目がカタログにある、部品の重複がない、形式を網羅している、タグの形が正しい |
| `mapping_consistency_spec.rb` | 抽出の出力に未定義の科目コードがない |
| `industry_formats_spec.rb` | 業種を追加したときに、実XBRLで形式判定から描画まで |

`unsupported` で保存済みの有報は、[再取込タスク](04_development_operations.md#取込の対応を広げた後の再取込)で取り直す。
