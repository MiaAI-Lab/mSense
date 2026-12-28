import SwiftUI

struct MigrationReview:View {
    @Environment(Monitor.self) var model
    @ObservedObject var flow:MigrationFlow
    let plan:MigrationPlan
    @State private var filter = ""
    @State private var flagged = false
    @State private var reading = false
    @Environment(\.narrow) private var narrow
    var selected:MigrationItem? {plan.items.first(where:{$0.id == flow.selected})}
    var visible:[MigrationItem] {plan.items.filter { item in
        (!flagged || !item.issues.isEmpty || item.natMarker || item.scheduled) && item.fields.matches(filter)
    }}
    var body:some View {
        if narrow {phone} else {wide.padding(.horizontal,Touch.size(0,22)).padding(.vertical,Touch.size(0,15))}
    }
    /// One page that scrolls as a whole. Opening a rule replaces it, with a way back on top.
    @ViewBuilder var phone:some View {
        if reading,let selected {
            VStack(alignment:.leading,spacing:0) {
                Button("All rules",systemImage:"chevron.left"){reading = false}.buttonStyle(Quiet())
                    .padding(.horizontal,16).padding(.vertical,12)
                detail(selected)
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        } else {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:14),count:2),spacing:14) {metrics}.panel()
                    if !plan.issues.isEmpty {
                        Notice(message:plan.issues.joined(separator:"\n"),icon:"exclamationmark.triangle.fill",tint:.coral)
                    }
                    verdict
                    HStack(spacing:10) {
                        SearchBox(text:$filter,hint:"Search saved rules")
                        filterButton
                    }
                    LazyVStack(spacing:0) {
                        ForEach(Array(visible.enumerated()),id:\.element.id) {index,item in
                            if index > 0 {Divider().padding(.leading,41).padding(.trailing,16)}
                            Button {flow.selected = item.id;reading = true} label:{ruleLine(item)}.buttonStyle(.plain)
                        }
                        if visible.isEmpty {EmptyCard(image:"magnifyingglass",title:"No matching rules",hint:"Try a shorter search or turn off the filter.")}
                    }.padding(.vertical,6).panel(0)
                }.padding(16)
            }.scrollDismissesKeyboard(.immediately)
        }
    }
    @ViewBuilder var metrics:some View {
        metric("Saved rules",plan.count,"square.stack.3d.up.fill",.iris)
        metric("Enabled",plan.active,"checkmark.circle.fill",.lime)
        metric("Disabled",plan.count - plan.active,"pause.circle.fill",.dim)
        metric("Scheduled",plan.scheduled,"calendar",.ice)
    }
    var filterButton:some View {
        Button {
            flagged.toggle()
        } label: {
            Image(systemName:"line.3.horizontal.decrease").foregroundStyle(flagged ? Color.accent : Color.ink)
        }.roundGlass().controlSize(.large)
            .accessibilityLabel("Only rules that need attention").accessibilityAddTraits(flagged ? .isSelected : [])
    }
    @ViewBuilder var verdict:some View {
        if plan.verified && !plan.blocked {
            Notice(message:"Matched the saved configuration and verified the order of all \(plan.count) rules.",icon:"checkmark.shield.fill",tint:.lime)
        } else if !plan.verified && !plan.blocked {
            Notice(message:"Check backup compares the full configuration in memory on " + thisDevice + ". It can contain secrets. Nothing is saved or changed.")
        } else {
            Notice(message:"Resolve the highlighted differences before staging any rules.",icon:"exclamationmark.circle.fill",tint:.amber)
        }
    }
    var wide:some View {
        VStack(alignment:.leading,spacing:13) {
            let columns = Array(repeating:GridItem(.flexible(),spacing:14),count:4)
            LazyVGrid(columns:columns,spacing:12) {metrics}.panel(13,radius:12)
            if !plan.issues.isEmpty {
                ScrollView {
                    Notice(message:plan.issues.joined(separator:"\n"), icon:"exclamationmark.triangle.fill",tint:.coral)
                }.frame(maxHeight:72)
            }
            HStack(alignment:.top,spacing:14) {
                VStack(spacing:9) {
                    HStack(spacing:8) {
                        SearchBox(text:$filter,hint:"Search saved rules")
                        Button {
                            flagged.toggle()
                        } label: {Image(systemName:flagged ? "line.3.horizontal.decrease.circle.fill":"line.3.horizontal.decrease.circle")
                                .font(.ui(18)).foregroundStyle(flagged ? Color.accent : Color.dim)
                        }.buttonStyle(.plain).help("Show only rules with issues, NAT references or schedules")
                    }.padding(.horizontal,11).padding(.top,11)
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(spacing:3) {
                                ForEach(visible) {item in
                                    Button {flow.selected = item.id;reading = true} label:{ruleLine(item)}
                                        .buttonStyle(.plain).id(item.id)
                                }
                                if visible.isEmpty {Text("No matching rules").smallText().padding(.vertical,30)}
                            }.padding(.horizontal,8).padding(.bottom,8)
                        }.onAppear {
                            if flow.selected > 5 {scroll.scrollTo(flow.selected,anchor:.center)}
                        }.onChange(of:filter) {selectVisible()}.onChange(of:flagged) {selectVisible()}
                    }
                }.frame(width:348).frame(maxHeight:.infinity).panel(0,radius:13)
                if let selected {
                    detail(selected).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                        .panel(0,radius:13)
                } else {
                    EmptyCard(image:"checkmark.shield", title:"No originals to migrate",
                              hint:"Managed rules are already editable from Firewall Rules.").frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            if plan.verified && !plan.blocked {
                Label("Matched the saved configuration and verified the order of all \(plan.count) rules.",systemImage:"checkmark.shield.fill")
                    .font(.ui(12, .medium)).foregroundStyle(Color.lime)
            } else if !plan.verified && !plan.blocked {
                Text("Check backup compares the full configuration in memory on " + thisDevice + ". It can contain secrets. Nothing is saved or changed.").smallText().fixedSize(horizontal:false,vertical:true)
            } else {
                Label("Resolve the highlighted differences before staging any rules.",systemImage:"exclamationmark.circle.fill")
                    .font(.ui(12, .medium)).foregroundStyle(Color.amber)
            }
        }
    }
    func selectVisible() {
        if !visible.contains(where:{$0.id == flow.selected}),let item = visible.first {flow.selected = item.id}
    }
    func metric(_ name:String,_ count:Int,_ icon:String,_ tone:Color) -> some View {
        HStack(spacing:10) {
            IconBox(name:icon,tint:tone,size:Touch.size(32,36))
            VStack(alignment:.leading,spacing:2) {
                Text(String(count)).titleFont(19).monospacedDigit()
                Text(name).smallText()
            }
            Spacer(minLength:0)
        }.frame(maxWidth:.infinity)
    }
    func ruleLine(_ item:MigrationItem) -> some View {
        let r = item.fields
        let checked = !narrow && flow.selected == item.id
        let tone:Color = !item.issues.isEmpty ? .coral : item.natMarker ? .amber : item.scheduled ? .ice : .accent
        return HStack(spacing:10) {
            Text(String(format:"%02d",item.id+1)).font(.ui(11, .medium, design: .monospaced)).foregroundStyle(Color.dim)
            VStack(alignment:.leading,spacing:4) {
                Text(r.ruleTitle).font(.ui(13, .semibold)).lineLimit(1).foregroundStyle(Color.ink)
                Text((item.enabled ? "On" : "Off") + "  ·  " + r.firstValue("action").capitalized + "  ·  " + model.displayInterface(r.ruleInterface))
                    .font(.ui(11)).foregroundStyle(item.enabled || Touch.on ? Color.dim:Color.amber).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Image(systemName:!item.issues.isEmpty ? "exclamationmark.triangle.fill" : item.natMarker ? "link" : item.scheduled ? "clock" : plan.verified ? "checkmark.circle" : "chevron.right")
                .foregroundStyle(tone).frame(width:18)
        }.padding(.horizontal,narrow ? 16:10).padding(.vertical,Touch.size(9,11)).contentShape(Rectangle())
            .background(checked ? Color.pick(0.14):.clear,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).stroke(checked ? Color.pick(0.3):.clear))
            .accessibilityAddTraits(checked ? .isSelected:[])
    }
    func detail(_ item:MigrationItem) -> some View {
        let r = item.fields
        let basic:Set<String> = ["description","enabled","action","protocol","source_net","source_port","source_not","destination_net","destination_port","destination_not","interface","interfacenot","sequence","direction","ipprotocol","quick","log","statetype","sched"]
        let more = r.keys.sorted().filter{!basic.contains($0) && !r.firstValue($0).isEmpty && !(FormSchema.booleans.contains($0) && r[$0] == "0")}
        return ScrollView {
            VStack(alignment:.leading,spacing:13) {
                HStack {
                    Text("RULE \(item.id + 1)  /  NATIVE PREVIEW").eyebrow()
                    Spacer()
                    Badge(title:item.enabled ? "Enabled":"Disabled",tone:item.enabled ? .lime:.dim)
                }
                Text(r.ruleTitle).titleFont(19).textSelection(.enabled)
                if !item.issues.isEmpty {
                    Notice(message:item.issues.joined(separator:"\n"),icon:"exclamationmark.triangle.fill",tint:.coral)
                }
                if item.natMarker && !plan.verified {
                    Notice(message:"This entry has a NAT reference. Check the backup to look for a saved forward with the same ID.",icon:"link",tint:.amber)
                }
                ForEach(item.notes,id:\.self) {note in Notice(message:note,icon:item.natMarker ? "link":"clock",tint:item.natMarker ? .amber:.ice)}
                HStack {
                    Badge(title:r.field("action").capitalized,tone:r["action"] == "pass" ? .lime:.coral)
                    Badge(title:r.family,tone:.dim)
                    Badge(title:r.firstValue("protocol").uppercased(),tone:.ice)
                }
                VStack(alignment:.leading,spacing:8) {
                    Label(r.endpoint("source"),systemImage:"arrow.up.right").fontWeight(.medium)
                    Divider()
                    Label(r.endpoint("destination"),systemImage:"arrow.down.right").fontWeight(.medium)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(Touch.size(11,14)).fieldSurface()
                pair("Interface",model.displayInterface(r.ruleInterface))
                pair("Direction",plan.schema.label("direction",r.firstValue("direction")))
                pair("Sequence",r.field("sequence"))
                if let priority = item.priority {
                    pair("Priority",priority == 200000 ? "Floating" : priority == 400000 ? "Interface":"Group")
                }
                if item.scheduled {pair("Schedule",plan.schema.label("sched",r.firstValue("sched")))}
                pair("Stop on match",r.flag("quick") ? "Yes":"No")
                pair("Logging",r.flag("log") ? "On":"Off")
                pair("State tracking",plan.schema.label("statetype",r.firstValue("statetype")))
                ForEach(more,id:\.self) {key in pair(FormSchema.title(key),plan.schema.label(key,r.firstValue(key)))}
                if item.wasClassifiedAutomatic {
                    Text("OPNsense marked this entry automatic. It has a saved rule reference.").smallText()
                }
            }.padding(17).textSelection(.enabled)
        }.id(item.id)
    }
    func pair(_ key:String,_ value:String) -> some View {
        HStack(alignment:.firstTextBaseline) {
            Text(key).smallText()
            Spacer()
            Text(value).font(.ui(12, .medium)).multilineTextAlignment(.trailing)
        }
    }
}
