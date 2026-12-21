export class Palette {
  background: string;
  surface: string;
  text: string;
  secondary: string;
  selected: string;
  toolbar: string;
  accent: string;
  constructor(background: string, surface: string, text: string, secondary: string, selected: string, toolbar: string, accent: string) {
    this.background = background;
    this.surface = surface;
    this.text = text;
    this.secondary = secondary;
    this.selected = selected;
    this.toolbar = toolbar;
    this.accent = accent;
  }
}
export const light = new Palette('#E6EAFA', '#F4F6FF', '#171D33', '#535D80', '#D6DFFF', '#E8EDFF', '#376BF0');
export const dark = new Palette('#111A32', '#19243F', '#EDF2FF', '#AAB7D6', '#32477A', '#202D4D', '#8AAFFF');

// Change only RGB so outline icons retain their transparent interiors in dark mode.
export const lightIconFilter = new ColorFilter([
  0, 0, 0, 0, 0.93,
  0, 0, 0, 0, 0.95,
  0, 0, 0, 0, 1,
  0, 0, 0, 1, 0,
]);
