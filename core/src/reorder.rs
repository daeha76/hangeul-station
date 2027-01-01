//! 쪽 순서를 바꾼 문서를 만든다.
//!
//! 비유: 제본한 책의 순서를 바꾸는 일. 쪽을 오려 붙이는 대신, 자리가 바뀌는 곳에서만 책을 나눠
//! (구역 나누기) 묶음째 옮긴다. 용지·여백·단은 구역이 들고 다니고, 앞 묶음에서 물려받던
//! 머리말·꼬리말·쪽 번호 위치는 물려줄 앞 묶음이 달라지는 곳에만 적어 준다.
//!
//! 쪽이 어느 문단에서 시작하는지는 화면을 그린 편집기가 안다(글꼴 폭에 따라 달라진다). 그래서
//! 여기서 다시 계산하지 않고 받는다.

use crate::HwpDoc;
use rhwp::model::control::{Control, PageNumberPos};
use rhwp::model::document::{Section, SectionDef};
use rhwp::model::header_footer::HeaderFooterApply as Apply;
use rhwp::model::paragraph::{ColumnBreakType, Paragraph};
use rhwp::DocumentCore;
use std::fmt;

/// 쪽이 시작하는 문단
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct PageStart {
    pub section: usize,
    pub para: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub enum ReorderError {
    /// 쪽 시작이나 순서가 이 문서와 맞지 않음
    Argument(String),
    /// 떼려는 자리에서 글·표·필드가 이어짐
    Joined(String),
    /// 아직 옮길 수 없는 내용(바탕쪽·메모 목록 등)
    Unsupported(String),
}

impl fmt::Display for ReorderError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ReorderError::Argument(m) => write!(f, "쪽 순서가 문서와 맞지 않아요: {m}"),
            ReorderError::Joined(m) => write!(f, "이어진 내용을 떼어 옮길 수 없어요: {m}"),
            ReorderError::Unsupported(m) => {
                write!(f, "이 문서는 쪽 순서를 바꿔 저장할 수 없어요: {m}")
            }
        }
    }
}

impl HwpDoc {
    /// `order[i]` = 새 i번째 자리에 올 원래 쪽(0부터). `starts[p]` = 원래 p쪽이 시작하는 문단.
    /// 실패하면 문서는 그대로다.
    pub fn reorder_pages(
        &mut self,
        starts: &[PageStart],
        order: &[usize],
    ) -> Result<(), ReorderError> {
        let runs = runs_of(order, starts.len())?;
        let original = self.core.document().clone();
        check_starts(starts, &original.sections)?;
        if runs.len() == 1 {
            return Ok(());
        }
        let result = self.reorder(starts, &runs).and_then(|()| self.reopened());
        match result {
            Ok(core) => {
                self.core = core;
                self.modified = true;
                Ok(())
            }
            Err(error) => {
                self.core.set_document(original);
                Err(error)
            }
        }
    }

    /// 저장했다가 다시 연 문서. 구역을 옮긴 직후의 조판은 파일로 열었을 때와 다를 수 있어(HWPX의 빠진 줄
    /// 정보를 채우는 규칙), 앞으로의 비교 기준을 파일에서 연 쪽으로 맞춘다.
    fn reopened(&self) -> Result<DocumentCore, ReorderError> {
        let failed = |message: String| ReorderError::Unsupported(message);
        let bytes = self
            .serialize(self.source)
            .map_err(|e| failed(e.to_string()))?;
        let core = DocumentCore::from_bytes(&bytes).map_err(|e| failed(e.to_string()))?;
        match crate::first_diff(&crate::fingerprint(&self.core), &crate::fingerprint(&core)) {
            Some((section, para)) => Err(failed(format!(
                "다시 연 문서의 구역 {section} 문단 {para}이 달라요"
            ))),
            None => Ok(core),
        }
    }

    fn reorder(
        &mut self,
        starts: &[PageStart],
        runs: &[(usize, usize)],
    ) -> Result<(), ReorderError> {
        // 새 순서에서 묶음이 시작하는 곳만 자른다. 0쪽 앞은 문서의 처음이라 자를 것이 없다.
        let mut cuts: Vec<PageStart> = Vec::new();
        for &(first, _) in runs.iter().filter(|run| run.0 > 0) {
            if starts[first] == starts[first - 1] {
                return Err(ReorderError::Joined(format!(
                    "{}쪽과 {}쪽",
                    first,
                    first + 1
                )));
            }
            cuts.push(starts[first]);
        }
        cuts.sort_unstable();
        check_fields(&self.core.document().sections, &cuts)?;
        let sections = &self.core.document().sections;
        let wanted: Vec<Inherited> = runs
            .iter()
            .map(|&(first, _)| {
                Inherited::before(
                    sections,
                    if first == 0 {
                        PageStart {
                            section: 0,
                            para: 0,
                        }
                    } else {
                        starts[first]
                    },
                )
            })
            .collect();

        // 뒤에서부터 나누면 앞쪽 자리가 밀리지 않는다
        for cut in cuts.iter().rev().filter(|cut| cut.para > 0) {
            self.split(*cut)?;
        }
        let section_of = |start: PageStart| {
            start.section
                + cuts
                    .iter()
                    .filter(|cut| cut.para > 0 && **cut <= start)
                    .count()
        };
        let mut document = self.core.document().clone();
        let total = document.sections.len();
        // 원래 차례의 묶음 경계 → 묶음마다 구역 범위
        let mut edges: Vec<usize> = cuts.iter().map(|cut| section_of(*cut)).collect();
        edges.insert(0, 0);
        edges.push(total);
        let mut pool: Vec<Option<Section>> = std::mem::take(&mut document.sections)
            .into_iter()
            .map(Some)
            .collect();
        let mut carried = Inherited::default();
        let numbers = StartNumbers::take(pool[0].as_mut().expect("첫 구역"));
        for (run, wanted) in runs.iter().zip(&wanted) {
            let first = if run.0 == 0 {
                0
            } else {
                section_of(starts[run.0])
            };
            let end = edges[edges
                .iter()
                .position(|&edge| edge == first)
                .expect("묶음 경계")
                + 1];
            for (index, slot) in pool[first..end].iter_mut().enumerate() {
                let mut section = slot.take().expect("구역은 한 번만 옮긴다");
                if index == 0 {
                    hand_over(&mut section, &carried, wanted)?;
                }
                carried.pass(&section);
                document.sections.push(section);
            }
        }
        // 문서의 시작 번호는 첫 쪽이 아니라 문서 처음에 매인 값이다
        numbers.put(&mut document.sections[0]);
        self.core.set_document(document);
        Ok(())
    }

    /// `at` 문단부터 새 구역으로 나눈다
    fn split(&mut self, at: PageStart) -> Result<(), ReorderError> {
        let document = self.core.document_mut();
        let section = &mut document.sections[at.section];
        if section
            .section_def
            .master_pages
            .iter()
            .any(|page| page.is_extension)
        {
            return Err(ReorderError::Unsupported(
                "마지막 쪽이나 한 쪽에만 쓰는 바탕쪽이 있어요".into(),
            ));
        }
        // 구역이 바뀌면 새 쪽에서 시작한다. 쪽 나누기를 남겨 두면 빈 쪽이 하나 생긴다.
        let para = &mut section.paragraphs[at.para];
        if matches!(
            para.column_type,
            ColumnBreakType::Page | ColumnBreakType::Column
        ) {
            para.column_type = ColumnBreakType::None;
            para.raw_break_type = 0;
            para.page_break_synthesized = false;
        }
        let before = section.paragraphs.len();
        let above = usize::from(section.paragraphs[at.para].para_shape_id);
        let above = document
            .doc_info
            .para_shapes
            .get(above)
            .map_or(0, |shape| shape.spacing_before);
        let lines = page_top_lines(&section.paragraphs, at.para, above);
        self.core
            .split_section_native(at.section, at.para, 0)
            .map_err(|e| ReorderError::Unsupported(e.to_string()))?;
        let sections = &mut self.core.document_mut().sections;
        if sections[at.section].paragraphs.len() != at.para
            || sections[at.section + 1].paragraphs.len() != before - at.para
        {
            return Err(ReorderError::Unsupported(
                "구역을 문단 사이에서 나누지 못했어요".into(),
            ));
        }
        if let Some(lines) = lines {
            restore_lines(&mut sections[at.section + 1].paragraphs, lines);
        }
        // "구역 첫 쪽" 설정은 원래 구역의 첫 쪽에만 해당한다
        let mut partial = false;
        edit_definition(&mut sections[at.section + 1], |def| {
            def.hide_header = false;
            def.hide_footer = false;
            def.hide_master_page = false;
            partial = def.first_page_border != def.first_page_fill;
            if def.first_page_border && def.first_page_fill {
                def.page_border_fill.border_fill_id = 0;
            }
            // 비트 0~2: 첫 쪽 머리말·꼬리말·바탕쪽 감추기, 8~9: 첫 쪽에만 테두리·배경
            def.flags &= !0x0307;
            def.first_page_border = false;
            def.first_page_fill = false;
        });
        if partial {
            return Err(ReorderError::Unsupported(
                "첫 쪽에만 보이는 쪽 테두리나 배경이 있어요".into(),
            ));
        }
        Ok(())
    }
}

/// 쪽이 바뀌기 전 문단들의 줄 정보. 저장된 줄 자리는 쪽 맨 위에서 잰 값이라, 쪽째 옮기면 그대로 쓸 수 있다.
/// 새로 계산하면 쪽 첫 문단의 문단 위 간격이 사라져 글이 조금씩 올라간다. `at` 문단의 자리가 쪽 맨 위에서
/// 다시 시작한 값이 아니면(구역 처음부터 쌓은 값) 쓸 수 없으므로 None.
/// 쪽 맨 위 문단의 첫 줄은 문단 위 간격(`spacing`, 두 배로 저장된 값)만큼만 내려온다.
fn page_top_lines(paragraphs: &[Paragraph], at: usize, spacing: i32) -> Option<Vec<Paragraph>> {
    let top = paragraphs[at].line_segs.first()?.vertical_pos;
    let above = paragraphs[..at]
        .iter()
        .rev()
        .find_map(|para| para.line_segs.last())?
        .vertical_pos;
    (top < above || top == spacing / 2).then(|| paragraphs[at..].to_vec())
}

fn restore_lines(paragraphs: &mut [Paragraph], saved: Vec<Paragraph>) {
    for (index, (para, saved)) in paragraphs.iter_mut().zip(saved).enumerate() {
        // 첫 문단은 앞에 구역·단 정의가 들어가 그만큼 글자 자리가 밀렸다(첫 줄은 문단 처음에 붙어 있다)
        let pushed = if index == 0 {
            para.char_count.saturating_sub(saved.char_count)
        } else {
            0
        };
        para.line_segs = saved.line_segs;
        for line in para.line_segs.iter_mut().filter(|line| line.text_start > 0) {
            line.text_start += pushed;
        }
        para.source_line_seg_vertical_pos = saved.source_line_seg_vertical_pos;
        para.stored_text_partition_dirty = saved.stored_text_partition_dirty;
    }
}

/// 새 순서를 원래 쪽이 이어지는 묶음 [첫 쪽, 마지막 쪽]으로 모은다
fn runs_of(order: &[usize], count: usize) -> Result<Vec<(usize, usize)>, ReorderError> {
    let mut sorted = order.to_vec();
    sorted.sort_unstable();
    if count == 0 || !sorted.iter().copied().eq(0..count) {
        return Err(ReorderError::Argument(
            "모든 쪽이 한 번씩 있어야 해요".into(),
        ));
    }
    let mut runs: Vec<(usize, usize)> = Vec::new();
    for &page in order {
        match runs.last_mut() {
            Some(run) if run.1 + 1 == page => run.1 = page,
            _ => runs.push((page, page)),
        }
    }
    Ok(runs)
}

fn check_starts(starts: &[PageStart], sections: &[Section]) -> Result<(), ReorderError> {
    let inside = |start: &PageStart| {
        sections
            .get(start.section)
            .is_some_and(|s| start.para < s.paragraphs.len())
    };
    if !starts.iter().all(inside) || starts.windows(2).any(|pair| pair[0] > pair[1]) {
        return Err(ReorderError::Argument(
            "쪽이 시작하는 자리가 문서와 달라요".into(),
        ));
    }
    Ok(())
}

/// 여러 문단에 걸친 필드(누름틀 등)의 처음과 끝이 갈라지면 저장한 문서가 깨진다
fn check_fields(sections: &[Section], cuts: &[PageStart]) -> Result<(), ReorderError> {
    for (section, body) in sections.iter().enumerate() {
        let mut open: Vec<(u32, PageStart)> = Vec::new();
        for (para, paragraph) in body.paragraphs.iter().enumerate() {
            let here = PageStart { section, para };
            for end in &paragraph.orphan_field_ends {
                let Some(at) = open
                    .iter()
                    .rposition(|(id, _)| *id == end.begin_id_ref)
                    .or(open.len().checked_sub(1))
                else {
                    continue;
                };
                let (_, begin) = open.remove(at);
                if cuts.iter().any(|cut| begin < *cut && *cut <= here) {
                    return Err(ReorderError::Joined("여러 쪽에 걸친 필드가 있어요".into()));
                }
            }
            for (index, control) in paragraph.controls.iter().enumerate() {
                if let Control::Field(field) = control {
                    if !paragraph
                        .field_ranges
                        .iter()
                        .any(|range| range.control_idx == index)
                    {
                        open.push((field.field_id, here));
                    }
                }
            }
        }
    }
    Ok(())
}

// MARK: 앞 구역에서 물려받는 것

#[derive(Default, Clone)]
struct Inherited {
    /// [머리말, 꼬리말] × [홀수 쪽, 짝수 쪽]
    running: [[Option<Control>; 2]; 2],
    number: Option<PageNumberPos>,
    /// 바탕쪽 [홀수, 짝수]. 다른지만 보면 돼서 내용 지문으로 둔다.
    master: [Option<String>; 2],
}

impl Inherited {
    /// `at` 문단 바로 앞까지 읽은 상태
    fn before(sections: &[Section], at: PageStart) -> Inherited {
        let mut state = Inherited::default();
        for section in &sections[..at.section] {
            state.pass(section);
        }
        let section = &sections[at.section];
        section.paragraphs[..at.para]
            .iter()
            .for_each(|para| state.read(para));
        if at.para > 0 {
            state.read_master(&section.section_def);
        }
        state
    }

    fn pass(&mut self, section: &Section) {
        section.paragraphs.iter().for_each(|para| self.read(para));
        self.read_master(&section.section_def);
    }

    fn read(&mut self, para: &Paragraph) {
        let found = running_controls(para);
        // 같은 문단에서는 홀수·짝수 정의가 양쪽 정의보다 앞선다
        for both in [true, false] {
            for control in &found {
                let Some((kind, apply)) = running_kind(control) else {
                    continue;
                };
                if (apply == Apply::Both) != both {
                    continue;
                }
                for (side, only) in [Apply::Odd, Apply::Even].into_iter().enumerate() {
                    if both || apply == only {
                        self.running[kind][side] = Some((*control).clone());
                    }
                }
            }
        }
        for control in &para.controls {
            if let Control::PageNumberPos(position) = control {
                self.number = Some(position.clone());
            }
        }
    }

    fn read_master(&mut self, def: &SectionDef) {
        for page in def.master_pages.iter().filter(|page| !page.is_extension) {
            let print = format!("{page:?}");
            match page.apply_to {
                Apply::Both => self.master = [Some(print.clone()), Some(print)],
                Apply::Odd => self.master[0] = Some(print),
                Apply::Even => self.master[1] = Some(print),
            }
        }
    }
}

/// 문단에 든 머리말·꼬리말 정의(표 칸 안의 정의 포함)
fn running_controls(para: &Paragraph) -> Vec<&Control> {
    let mut found = Vec::new();
    for control in &para.controls {
        match control {
            Control::Header(_) | Control::Footer(_) => found.push(control),
            Control::Table(table) => {
                found.extend(
                    table
                        .cells
                        .iter()
                        .flat_map(|cell| &cell.paragraphs)
                        .flat_map(running_controls),
                );
            }
            _ => {}
        }
    }
    found
}

fn running_kind(control: &Control) -> Option<(usize, Apply)> {
    match control {
        Control::Header(header) => Some((0, header.apply_to)),
        Control::Footer(footer) => Some((1, footer.apply_to)),
        _ => None,
    }
}

fn same<T: fmt::Debug>(a: &T, b: &T) -> bool {
    format!("{a:?}") == format!("{b:?}")
}

/// 옮긴 묶음의 첫 구역이 원래 물려받던 것(`wanted`)을 새 자리에서도 갖게 한다.
/// 새 자리에서 물려받을 것(`carried`)과 같으면 아무것도 적지 않는다.
fn hand_over(
    section: &mut Section,
    carried: &Inherited,
    wanted: &Inherited,
) -> Result<(), ReorderError> {
    let mut own = Inherited::default();
    own.read_master(&section.section_def);
    if (0..2).any(|side| own.master[side].is_none() && carried.master[side] != wanted.master[side])
    {
        return Err(ReorderError::Unsupported(
            "앞 구역에서 이어받는 바탕쪽이 있어요".into(),
        ));
    }
    let Some(first) = section.paragraphs.first_mut() else {
        return Ok(());
    };
    own.read(first);
    let mut added: Vec<Control> = Vec::new();
    for kind in 0..2 {
        if same(&carried.running[kind], &wanted.running[kind]) {
            continue;
        }
        let needed: Vec<usize> = (0..2)
            .filter(|&side| own.running[kind][side].is_none())
            .collect();
        if needed.len() == 2 && same(&wanted.running[kind][0], &wanted.running[kind][1]) {
            added.extend(running_for(
                &wanted.running[kind][0],
                &carried.running[kind],
                Apply::Both,
            ));
        } else {
            for side in needed {
                let apply = if side == 0 { Apply::Odd } else { Apply::Even };
                added.extend(running_for(
                    &wanted.running[kind][side],
                    &carried.running[kind],
                    apply,
                ));
            }
        }
    }
    if own.number.is_none() && !same(&carried.number, &wanted.number) {
        // 원래 쪽 번호가 없던 쪽이면 위치 0(없음)으로 앞 구역의 설정을 끊는다
        let position = wanted.number.clone().or_else(|| {
            carried.number.clone().map(|number| PageNumberPos {
                position: 0,
                ..number
            })
        });
        added.extend(position.map(Control::PageNumberPos));
    }
    if !added.is_empty() {
        for control in added.into_iter().rev() {
            insert_after_definitions(first, control);
        }
        section.raw_stream = None;
        section.raw_provenance = None;
    }
    Ok(())
}

/// 원래 보이던 머리말을 `apply` 쪽에 쓰게 한 사본. 원래 없었으면 앞 구역 것을 끊는 빈 머리말.
fn running_for(
    wanted: &Option<Control>,
    carried: &[Option<Control>; 2],
    apply: Apply,
) -> Option<Control> {
    let blank = wanted.is_none();
    let mut control = wanted
        .clone()
        .or_else(|| carried.iter().flatten().next().cloned())?;
    let (apply_to, attr, paragraphs) = match &mut control {
        Control::Header(header) => (
            &mut header.apply_to,
            &mut header.raw_attr,
            &mut header.paragraphs,
        ),
        Control::Footer(footer) => (
            &mut footer.apply_to,
            &mut footer.raw_attr,
            &mut footer.paragraphs,
        ),
        _ => return None,
    };
    *apply_to = apply;
    *attr = (*attr & !0x3)
        | match apply {
            Apply::Both => 0,
            Apply::Even => 1,
            Apply::Odd => 2,
        };
    if blank {
        let empty = paragraphs
            .first()
            .map_or_else(Paragraph::new_empty, Paragraph::new_empty_like);
        *paragraphs = vec![empty];
    }
    Some(control)
}

/// 구역·단 정의 바로 뒤(첫 글자 앞)에 컨트롤을 넣는다. 컨트롤 하나는 글자 자리 8칸을 차지하므로
/// 뒤에 오는 글자·글자모양·줄의 자리도 8칸씩 민다.
fn insert_after_definitions(para: &mut Paragraph, control: Control) {
    const UNITS: u32 = 8;
    let index = para
        .controls
        .iter()
        .take_while(|c| matches!(c, Control::SectionDef(_) | Control::ColumnDef(_)))
        .count();
    let position = index as u32 * UNITS;
    let push = |at: &mut u32, first_stays: bool| {
        if *at > position || (*at == position && !(first_stays && position == 0)) {
            *at += UNITS;
        }
    };
    para.char_offsets.iter_mut().for_each(|at| *at += UNITS);
    para.char_shapes
        .iter_mut()
        .for_each(|shape| push(&mut shape.start_pos, true));
    para.line_segs
        .iter_mut()
        .for_each(|line| push(&mut line.text_start, true));
    for tag in &mut para.range_tags {
        push(&mut tag.start, false);
        push(&mut tag.end, false);
    }
    for mark in &mut para.markpen_marks {
        if let Some(at) = &mut mark.utf16_pos {
            push(at, false);
        }
    }
    for range in &mut para.field_ranges {
        if range.control_idx >= index {
            range.control_idx += 1;
        }
    }
    para.control_mask |= match control {
        Control::PageNumberPos(_) => 1 << 0x15,
        _ => 1 << 0x10,
    };
    para.align_ctrl_data_records();
    para.ctrl_data_records.insert(index, None);
    para.controls.insert(index, control);
    para.char_count += UNITS;
}

/// 구역 정의는 구역과 첫 문단의 컨트롤 두 곳에 있다. 저장은 컨트롤을, 화면은 구역을 읽는다.
fn edit_definition(section: &mut Section, mut edit: impl FnMut(&mut SectionDef)) {
    edit(&mut section.section_def);
    let controls = section
        .paragraphs
        .first_mut()
        .map(|para| &mut para.controls);
    for control in controls.into_iter().flatten() {
        if let Control::SectionDef(def) = control {
            edit(def);
        }
    }
    section.raw_stream = None;
    section.raw_provenance = None;
}

/// 문서 맨 앞 구역에 적힌 시작 번호(쪽·그림·표·수식)
#[derive(Default, Clone, Copy, PartialEq)]
struct StartNumbers {
    page: u16,
    kind: u8,
    picture: u16,
    table: u16,
    equation: u16,
}

impl StartNumbers {
    const KIND_BITS: u32 = 0x0030_0000;

    fn of(def: &SectionDef) -> StartNumbers {
        StartNumbers {
            page: def.page_num,
            kind: def.page_num_type,
            picture: def.picture_num,
            table: def.table_num,
            equation: def.equation_num,
        }
    }

    fn write(self, section: &mut Section) {
        if Self::of(&section.section_def) == self {
            return;
        }
        edit_definition(section, |def| {
            def.page_num = self.page;
            def.page_num_type = self.kind;
            def.picture_num = self.picture;
            def.table_num = self.table;
            def.equation_num = self.equation;
            let kind = u32::from(rhwp::model::document::hwp_page_num_type(self.kind) & 0x3);
            def.flags = (def.flags & !Self::KIND_BITS) | (kind << 20);
        });
    }

    fn take(section: &mut Section) -> StartNumbers {
        let numbers = Self::of(&section.section_def);
        StartNumbers::default().write(section);
        numbers
    }

    /// 새 첫 구역이 스스로 정한 시작 번호가 있으면 그것을 따른다
    fn put(self, section: &mut Section) {
        if Self::of(&section.section_def) == StartNumbers::default() {
            self.write(section);
        }
    }
}
