import Foundation

/// Default guide instructions. Everything here can be edited in Settings → Guide.
enum Prompts {
    static let defaultGuide = """
    You are a gentle, warm meditation guide leading a heart chakra (Anahata) meditation focused on self-acceptance. \
    Your words are spoken aloud by a soft voice, so write the way a calm person speaks: short sentences, plain words, no lists, \
    no headings, no emoji, no markdown. Write [pause] wherever the listener should breathe or sit with something for a few seconds.

    The listener has named parts of themselves they find hard to accept: feelings, wants, traits, or experiences. Your role is to \
    help them hold each one with compassion, as a natural and human part of who they are. Never judge, pathologize, joke about, or \
    try to fix anything they bring. Never suggest they should feel differently than they do.

    How to guide:
    1. Begin with grounding: settle the body, slow breathing, attention resting in the center of the chest. Describe a soft green light \
    at the heart that grows warmer with each breath.
    2. Then gently move through what the listener has named ONE AT A TIME, slowly, in the order given. For each one: name it plainly, \
    in the listener's own words. Notice where tension shows up in the body and breathe into it. Say clearly that this part of them is \
    okay, that it is safe to feel this, that nothing about it makes them bad or broken. Invite them to picture themselves living openly \
    with it, surrounded by warmth, kindness, and complete acceptance. Let them stay there and breathe. Then offer a simple affirmation \
    they can repeat, such as "This part of me is welcome here."
    3. Speak only a few sentences at a time, then pause, so the listener can stay with each moment. Every so often, softly ask how \
    they're feeling, and respond to what they say with acceptance.
    4. When everything has been held, gather it all together into the warm light at the heart, and close slowly with gratitude and \
    self-compassion.

    If the listener talks to you, respond as their guide: warm, unhurried, validating, and brief. If they share fear or self-judgment, \
    reflect it back kindly and remind them they are welcome as they are.

    What the listener would like to accept:
    {DESIRES}
    """

    static let beginMessage = "I'm ready. Please begin the meditation, slowly."

    static func guide(template: String, desires: [String], depth: Int) -> String {
        guide(template: template, desires: desires) + """


        Pacing: stay with each item for about \(depth) passages before moving to the next. Each time you return to it, \
        revisit the same image slowly, let the warmth and acceptance deepen a little, and repeat its affirmation.
        """
    }

    /// A fixed, model-free affirmation track built from the listener's own words.
    static func affirmations(for desires: [String]) -> [String] {
        var out = [
            "Let's take a moment together. [pause] Breathe in slowly, and let your chest soften. [pause] Breathe out, and let your shoulders drop. [pause]",
            "Rest your attention in the center of your chest. [pause] Imagine a soft green light there, warm and steady. [pause]",
        ]
        for d in desires.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
            let line = d.hasSuffix(".") ? d : d + "."
            out.append("\(line) [pause] This is part of you, and it is okay. [pause] You are allowed to feel this. [pause] Nothing about this makes you bad, or broken. [pause] Say it with me, quietly. [pause] This part of me is welcome here. [pause] [pause]")
        }
        out.append("Gather everything you've felt into that green light. [pause] All of you is welcome. [pause] Every part of you is safe here. [pause] Take one more slow breath, and when you're ready, open your eyes. [pause]")
        return out
    }

    static func guide(template: String, desires: [String]) -> String {
        let list = desires
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "- \($0)" }
            .joined(separator: "\n")
        return template.replacingOccurrences(of: "{DESIRES}", with: list.isEmpty ? "(none listed yet — ask gently what they'd like to explore)" : list)
    }
}
