import Testing
@testable import OrbitDeskCore

struct MarkdownMathTests {
    @Test func objectiveSurvivesMarkdown() throws {
        let equation = #"V^*=\max_{z,v,y}\sum_{s\in U_c}v_s,\qquad \text{约束为}\quad\sum_{s\in U_c}v_s\ge V^*"#
        let parsed = try #require(MarkdownMath("**目标函数**：$$" + equation + "$$，其中 $v_s$ 是变量。"))
        #expect(parsed.formulas.map(\.tex) == [equation, "v_s"])
        #expect(parsed.formulas.map(\.display) == [true, false])
        #expect(parsed.formulas[0].source == "$$" + equation + "$$")
        #expect(!parsed.markdown.contains("V^*"))
    }

    @Test func delimitersAndCode() throws {
        let raw = #"`$sample$`、\$5、\(x_i\)、\[x^2\] 以及 $2 + 3$"#
        let parsed = try #require(MarkdownMath(raw))
        #expect(parsed.formulas.map(\.tex) == ["x_i", "x^2", "2 + 3"])
        #expect(parsed.formulas.map(\.display) == [false, true, false])
        #expect(MarkdownBlock.parse("```tex\n$$x$$\n```") == [.code("tex", "$$x$$")])
    }

    @Test func amountsAndIncompleteInput() {
        for raw in ["价格 $5 和 $10", "$100", "$$V^*=", "$unclosed", #"成本 \$20"#, #"未完成 \[abc"#] {
            #expect(MarkdownMath(raw) == nil)
        }
    }

    @Test func alignedDisplayIsOneBlock() throws {
        let formula = #"""
        $$
        \begin{aligned}
        a &= b \\
        + c &= d
        \end{aligned}
        $$
        """#
        let blocks = MarkdownBlock.parse("推导\n" + formula + "\n结论")
        #expect(blocks == [.paragraph("推导"), .paragraph(formula), .paragraph("结论")])
        let math = try #require(MarkdownMath(formula))
        #expect(math.formulas.first?.display == true)
        #expect(math.formulas.first?.tex.contains(#"\begin{aligned}"#) == true)
    }
}
