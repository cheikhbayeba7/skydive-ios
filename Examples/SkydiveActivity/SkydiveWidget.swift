import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private struct Badge: View {
    let size: CGFloat
    var turns = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            SkydiveEmblem(size:size,compact:true)
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(turns)*36))
                .animation(reduceMotion ? nil : .smooth(duration:0.46),value:turns)
            // Keep the original center aligned. Blend outside the cursor's
            // full radius so no rotated cursor edges peek through.
            SkydiveEmblem(size:size,compact:true)
                .mask {
                    RadialGradient(colors:[.black,.clear],center:.center,
                                   startRadius:size*0.29,endRadius:size*0.36)
                }
                .accessibilityHidden(true)
        }
    }
}

/// Ces boutons agissent sans ouvrir Skydive : le message reste à l'écran.
private struct ApprovalActions: View {
    let request: ApprovalRequest
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text(verbatim:request.text)
                .font(.footnote).lineLimit(3).privacySensitive()
                .fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
            HStack(spacing:10) {
                Button(intent:ApprovalIntent(request:request.id,approved:false)) {
                    Text(tr("Cancel")).frame(maxWidth:.infinity)
                }.tint(.gray)
                Button(intent:ApprovalIntent(request:request.id,approved:true)) {
                    Text(tr("Approve")).frame(maxWidth:.infinity)
                }.tint(.blue)
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent)
        }
    }
}

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:SkydiveAttributes.self) { context in
            if let request = context.state.approval {
                VStack(alignment:.leading,spacing:4) {
                    Text(tr(context.state.title)).font(.headline)
                    ApprovalActions(request:request)
                }.padding(14)
            } else {
            HStack(spacing:14) {
                Badge(size:48,turns:context.state.turns)
                VStack(alignment:.leading,spacing:3) {
                    HStack(spacing:6) {
                        Text("Skydive").font(.headline)
                        if let note = context.state.feedbackNote, note.needsAlert {
                            Text(tr(context.state.title)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    if let issue = context.state.issue {
                        Text(tr(issue.title)).font(.subheadline).foregroundStyle(.secondary)
                    } else if let note = context.state.feedbackNote, note.needsAlert {
                        Text(verbatim:note.text).font(.subheadline).lineLimit(3).privacySensitive()
                    } else {
                        Text(tr(context.state.sharingActive ? (context.state.voiceOff ? "Sharing screen" : "Sharing screen and microphone") : context.state.title))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
            }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Badge(size:40,turns:context.state.turns) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("Skydive").font(.headline)
                        Text(tr(context.state.title)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment:.leading,spacing:4) {
                        if let request = context.state.approval {
                            ApprovalActions(request:request)
                        } else if let issue = context.state.issue {
                            Text(tr(issue.hint)).font(.caption).foregroundStyle(.secondary)
                        }
                        if context.state.approval == nil, case .feedback(let note) = context.state.phase {
                            Text(verbatim:note.text)
                                .font(.subheadline).lineLimit(5).privacySensitive()
                                .fixedSize(horizontal:false,vertical:true)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                    .padding(.horizontal,8).padding(.bottom,6)
                }
            } compactLeading: {
                Badge(size:22,turns:context.state.turns)
            } compactTrailing: {
                if context.state.approval != nil {
                    Image(systemName:"hand.raised.fill").foregroundStyle(.orange)
                        .accessibilityLabel(tr(context.state.title))
                } else if context.state.issue != nil {
                    Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                        .accessibilityLabel(tr(context.state.title))
                } else if let note = context.state.feedbackNote, note.needsAlert {
                    HStack(spacing:3) {
                        if note.kind == .done {
                            Image(systemName:"checkmark.circle.fill")
                                .font(.caption2).foregroundStyle(Color.green)
                        } else if note.kind == .help {
                            Image(systemName:"exclamationmark.circle.fill")
                                .font(.caption2).foregroundStyle(Color.orange)
                        }
                        Text(verbatim:note.islandText)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .privacySensitive()
                    }
                    .accessibilityLabel(note.text)
                } else if context.state.sharingActive && context.state.voiceOff {
                    Image(systemName:"keyboard").font(.caption2)
                } else if context.state.sharingActive {
                    VoiceBars(levels:context.state.levels)
                } else if context.state.phase == .ready {
                    Image(systemName:"ellipsis")
                } else {
                    Image(systemName:"pause.fill").font(.caption2).foregroundStyle(.secondary)
                }
            } minimal: {
                if let note = context.state.feedbackNote, note.needsAlert {
                    let symbol = note.kind == .done ? "checkmark.circle.fill"
                        : (note.kind == .help ? "exclamationmark.circle.fill" : "bubble.left.fill")
                    let tint: Color = note.kind == .done ? .green
                        : (note.kind == .help ? .orange : .cyan)
                    Image(systemName:symbol)
                        .font(.caption2)
                        .foregroundStyle(tint)
                        .accessibilityLabel(note.text)
                } else {
                    Badge(size:22,turns:context.state.turns)
                }
            }
        }
    }
}

private struct VoiceBars: View {
    let levels: [Int]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing:2) {
            ForEach(levels.indices,id:\.self) { i in
                let taper = 1 - CGFloat(abs(i-2))*0.16
                Capsule()
                    .fill(LinearGradient(colors:[Color(red:0.72,green:0.98,blue:1),.cyan,.blue],
                                         startPoint:.top,endPoint:.bottom))
                    .frame(width:3,height:3+CGFloat(levels[i])*2*taper)
            }
        }
        .frame(width:27,height:20)
        .animation(reduceMotion ? nil : .easeOut(duration:0.12),value:levels)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(levels.max() ?? 0) of 8")
    }
}
