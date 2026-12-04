import SwiftUI
import Combine

struct CommunityStatus: Decodable {
    struct Board: Decodable {
        struct Row: Decodable { let rank:Int, nickname:String, total:Int64 }
        let day:String, rank:Int, entries:[Row]
    }
    let enabled:Bool?, pending:Bool?, alias:String?, endpoint:String?, message:String?, board:Board?
    static func load()->Self? {
        guard let data=try? Data(contentsOf:Snapshot.base.appendingPathComponent("leaderboard-status.json")) else{return nil}
        return try? JSONDecoder().decode(Self.self,from:data)
    }
}

@MainActor private final class CommunityForm: ObservableObject {
    @Published var status=CommunityStatus.load()
    @Published var address=""
    @Published var alias=""
    @Published var error=""
    @Published var busy=false
}

struct Leaderboard: View {
    @StateObject private var form=CommunityForm()
    @Environment(\.dismiss) private var dismiss
    var refresh:()->Void
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack{Text("每日 Token 排行榜").font(.title2.bold());Spacer();Button("完成"){dismiss()}}
            if form.status?.enabled==true || form.status?.pending==true {
                Text([form.status?.alias,form.status?.endpoint].compactMap{$0}.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                if let b=form.status?.board,b.day==Calendar8.key(Date()),form.status?.enabled==true {
                    Text("今日第 "+String(b.rank)+" 名").font(.title3.bold())
                    ForEach(Array(b.entries.enumerated()),id:\.offset){item in
                        HStack{Text("#"+String(item.element.rank)).foregroundStyle(.secondary).frame(width:38,alignment:.leading)
                            Text(item.element.nickname);Spacer();Text(item.element.total.formatted()+" Token").monospacedDigit()}
                    }
                }
                Text(form.status?.message ?? "").font(.caption).foregroundStyle(.secondary)
                HStack{Button("立即同步"){run("refresh")};if form.status?.enabled==true{Button("退出并撤回"){run("leave")}}}
            } else {
                Text("加入后，你指定的服务会收到昵称、UTC+8 日期和当天的 Token 总数。其他参与者可以看到前十名。退出会请求删除你的记录。").font(.callout)
                TextField("排行榜服务地址（HTTPS）",text:$form.address)
                TextField("公开昵称",text:$form.alias)
                Button("同意分享并加入"){run("join")}.disabled(form.address.isEmpty || form.alias.isEmpty)
            }
            if !form.error.isEmpty{Text(form.error).foregroundStyle(.orange).font(.caption)}
        }.disabled(form.busy).padding(20).frame(width:445)
    }
    private func run(_ action:String) {
        guard let script=Bundle.main.url(forResource:"community",withExtension:"py") else{return}
        let args=[script.path,action,Snapshot.base.path]+(action=="join" ? [form.address,form.alias] : [])
        form.busy=true
        Task {
            let success=await Task.detached(priority:.utility) {
                (try? Service.run(URL(fileURLWithPath:"/usr/bin/python3"),args))==0
            }.value
            form.busy=false;form.status=CommunityStatus.load()
            form.error=success ? "" : "操作未完成，请检查服务地址和昵称。"
            self.refresh()
        }
    }
}
