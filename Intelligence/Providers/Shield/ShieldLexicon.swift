import Foundation

enum ShieldLexicon {
    static func words(_ raw:String) -> Set<String> {
        Set(raw.lowercased().split(whereSeparator:\.isWhitespace).map(String.init))
    }

    // Many given names travel across languages. Keep the shared spellings once.
    static let given = words("""
    Adam Adrian Alex Alexander Alexis Alfred Alice Alicia Amanda Amelia Andrea Angela Anna Anne Anthony Anton Arthur Benjamin Bruno Carl
    Carlos Caroline Catherine Clara Daniel David Diana Diego Edward Elena Elisa Elizabeth Emma Eric Eva Felix Finn Gabriel George Hugo
    Isabel Isabella Jacob James Julia Julian Laura Leo Leon Liam Lisa Lucas Luca Luis Maria Marie Martin Max Michael Mia Mila Noah Oliver
    Olivia Oscar Paul Peter Rafael Richard Robert Robin Samuel Sara Sarah Simon Sofia Sophia Thomas Victor Victoria Vincent Zoe
    Aaron Abel Abraham Adeline Alan Albert Alberto Alexandra Alma Ana André Andy Angel Anita Antonio Ariana Arianna Audrey Aurora Bella
    Bianca Camila Carla Carmen Cecilia Charlotte Christian Christine Christopher Claire Claudia Cristina Damian Daniela Daniele Dominic
    Eleanor Emilia Emily Emilio Ethan Fabian Fabio Fernando Francesca Frank Grace Hannah Henry Jack Jasmine Jay Jessica Joel John Jonathan
    Joseph Joshua José Juan Julie Kevin Lara Linda Lorenzo Louis Louise Lucia Manuel Marco Marcus Mario Martha Matthew Maya Melissa Monica
    Nathan Natalie Nicolas Nina Nora Patrick Patricia Pedro Philip Renata Rosa Sandra Sebastian Silvia Stella Theo Valerie Veronica William
    Abigail Aiden Aidan Alison Allison Alistair Amy Andrew Annabelle Annie Ashley Austin Ava Bailey Barbara Ben Blake Brandon Brian Brooke
    Bruce Bryan Caleb Cameron Carol Carrie Casey Chad Charles Charlie Chelsea Cheryl Chloe Chris Cindy Connor Craig Daisy Dan Danielle
    Darren Dean Deborah Denise Derek Diane Donna Dylan Eddie Elijah Ella Ellen Elliot Elliott Erin Evelyn Faith Fiona Florence Francis Fred
    Gabriella Gavin Geoffrey Georgia Gordon Graham Grant Greg Gregory Hailey Harry Hazel Helen Ian Isaac Isabelle Ivy Jackson Jake Jane
    Janet Jason Jean Jeffrey Jennifer Jeremy Jerry Jesse Jill Joan Joe Jordan Josephine Josh Joyce Judith Judy Justin Karen Kate Katherine
    Katie Keith Kelly Kenneth Kim Kyle Lauren Lily Logan Lucy Luke Madeline Madison Margaret Marilyn Mark Mary Megan Michelle Molly Nancy
    Neil Nicholas Nicole Owen Pamela Penny Rachel Rebecca Riley Rob Roger Rose Ryan Samantha Scott Sean Sharon Shirley Sophie Stephen
    Steven Susan Taylor Terry Timothy Toby Tom Tyler Vanessa Walter Wendy Will Zachary Abby Addison Alana Alec Alexa Alvin Angelina Ariel
    Avery Barry Beau Becky Betty Beverly Billy Bonnie Brad Brady Brenda Bryce Candice Cara Cassandra Cassie Colin Cooper Courtney Dale Dana
    Daphne Darcy Dennis Dillon Dorothy Earl Eden Eli Elise Ellis Evan Frances Griffin Harold Heather Holly Hope Hunter Isla Jacqueline
    Jamie Janice Jasper Jayden Jenna Josie June Kai Kendall Kimberly Kirsten Kristin Lana Layla Leah Levi Lewis Lillian Lola Mason Melinda
    Melody Miles Morgan Naomi Paige Parker Phoebe Piper Savannah Shannon Shelby Sierra Skyler Stephanie Summer Sydney Theresa Violet Wyatt
    Xavier
    Ada Adele Aimee Amber Archie Ari Ash August Beth Bethany Bobby Bradley Brett Bridget Brittany Carly Carolyn Christina Cole Cynthia
    Dallas Dawn Douglas Drew Edith Ed Elsa Esther Farah Felicity Gail Gary Gemma Gina Glenn Guy Harriet Harrison Harvey Heidi Howard Hugh
    Jackie Jenny Jim Jimmy Jo Joanna Johnny Jonah Kayla Kerry Kieran Lois Lorraine Lydia Marian Marnie Matt Maxine Mike Nathaniel Nick
    Nolan Phil Quinn Ray Rhys Robbie Ron Ronald Ruby Russell Ruth Sally Sam Sasha Shane Shawn Sidney Steve Sue Ted Teresa Tina Todd Tony
    Tracy Trevor Troy Warren Wayne Wesley Whitney Zach
    Adèle Adrien Agathe Agnès Alain Alban Alexandre Alix Amélie Anaïs Antoine Armand Arnaud Aurélie Axel Baptiste Bastien Béatrice Benoît
    Bernard Bertrand Blanche Brigitte Camille Carole Cédric Célestin Céline Chantal Chloé Christophe Clémence Clément Coralie Cyril Damien
    Delphine Denis Didier Dominique Édouard Éléonore Élise Élodie Émile Émilie Emmanuel Enzo Étienne Fabien Fabrice Fanny Florian Franck
    François Françoise Frédéric Gaëlle Gaspard Gérard Gilles Guillaume Hélène Henri Inès Jacques Jeanne Jérôme Joël Jules Julien Juliette
    Laure Laurent Léa Léon Léo Lilou Lionel Loïc Luc Lucie Madeleine Manon Marc Marcel Margaux Marine Mathilde Mathieu Matthieu Maxime
    Mélanie Michel Morgane Nathalie Noémie Olivier Pascal Philippe Pierre Quentin Raphaël Rémi Romain Sébastien Serge Stéphane Sylvain Théo
    Thierry Valérie Yann Yves Achille Alphonse Anaëlle Anaelle Andréa Angèle Angélique Aurore Benoit Boris Brice Clovis Colette Constance
    Corentin Célestine Célia Edgar Edouard Eloise Elodie Emilie Emmanuelle Esteban Estelle Eugénie Faustine Florent Gael Gaston Gérald
    Grégory Guilhem Gustave Héloïse Honoré Ilan Jade Jérémie Jérémy Joséphine Justine Laetitia Lina Loan Lou Lucien Ludovic Mael Maëlys
    Maïa Marguerite Marion Mathéo Maxence Mélissa Muriel Noé Océane Pauline Philippine Pierre-Louis Raphaëlle Rémy René Romane Sabine
    Salomé Sandrine Solange Stéphanie Suzanne Sylvie Thibaut Tristan Valentine Victoire Yannick Yvonne
    Adrienne Aimé Aline Ambre Amélia Anatole Annette Apolline Augustin Bénédicte Capucine Cécile Clarisse Claude Clémentine Côme Corinne
    Élisabeth Émeric Éric Eugène Éva Félix Gabin Geneviève Georges Gilbert Gisèle Grégoire Hector Léonie Lilian Liliane Lise Maël Maëlle
    Margot Marius Mathis Maud Mireille Nadège Odile Perrine Renaud Solène Thibault Timothée Valentin Véronique Zoé
    Achim Adelheid Alina Anja Annika Antonia Armin Astrid Beate Benedikt Bernd Birgit Björn Britta Carsten Christoph Clemens Dieter Dirk
    Dominik Elias Elke Emil Erik Franz Friederike Friedrich Fritz Georg Gerhard Greta Günter Hanna Hannes Hans Harald Heike Heinz Helga
    Helmut Hendrik Henrik Herbert Hermann Holger Ines Jan Jana Jens Jonas Jörg Karin Karl Katrin Katja Klaus Klara Konrad Lars Lea Lena
    Leonie Levin Lukas Manfred Markus Matthias Maximilian Miriam Moritz Nadine Nele Niklas Otto Paula Petra Philipp Ralf Rainer Rolf Stefan
    Steffen Susanne Sven Tanja Tim Tobias Uwe Verena Werner Wolfgang Adriana Agnes Amalia Andreas Antje Arne Bastian Benno Bernhard Bertha
    Bettina Carina Christa Cornelia Dorothea Edeltraud Erna Falk Günther Gustav Henning Hilde Ilse Ingeborg Ingrid Jakob Johanna Johann
    Johanne Josef Jürgen Karla Kurt Lilly Lorenz Luisa Manuela Mara Marlene Mathias Melanie Mirko Monika Nadja Nico Pia Ralph Rita Rudolf
    Sabrina Selina Svenja Theodor Til Torsten Ulrich Ursula Viktor Volker Wilhelm
    Albrecht Amelie Anneliese Annemarie Anke Christiane Christof Dietrich Doris Eberhard Eduard Elisabeth Erich Ernst Ferdinand Franziska
    Frieda Gabriele Gerd Gerda Gisela Gregor Hannelore Heinrich Helena Hildegard Ida Ina Jochen Johannes Justus Karsten Katharina Kerstin
    Kilian Leonhard Lilli Lotta Lotte Ludwig Martina Norbert Oskar Roland Ronja Silke Stefanie Thorsten Till Viktoria
    Aarón Abril Adrián Agustín Ainara Alba Alejandro Alejandra Alfonso Álvaro Amaia Andrés Ángel Ángela Ariadna Beatriz Blanca Candela
    Carolina Catalina César Darío Eduardo Enrique Fátima Felipe Francisco Gabriela Gonzalo Guillermo Ignacio Inés Irene Ismael Javier Jesús
    Jimena Jorge Leonardo Lucía Marcos María Marta Martín Mateo Miguel Natalia Nicolás Noelia Pablo Pilar Raquel Raúl Ricardo Rocío Rubén
    Sergio Sofía Valentina Vicente Víctor Alejo Alonso Amparo Baltasar Belén Benjamín Bernardo Camilo Celia Concepción Danielita Dolores
    Domingo Emiliano Esperanza Estela Fabián Florencia Gloria Guadalupe Héctor Iván Joaquín Juana Julio León Leonor Leticia Lorena Lourdes
    Luz Marcelo Mariano Mauricio Mercedes Milagros Mónica Nieves Nuria Paloma Ramón Rebeca Roberto Rodrigo Salvador Santiago Susana Tomás
    Valeria Virginia Álex Ángelo
    Aitana Araceli Asier Benito Berta Borja Cristian Elías Eloy Ernesto Eugenia Federico Iker Inmaculada Jaime Josefina Julián Leandro Lía
    Magdalena Marcela Margarita Marina Montserrat Nacho Nadia Óscar Paco Sebastián Verónica Yolanda
    Adriano Agnese Alessandro Alessandra Alessio Angelo Beatrice Benedetta Camilla Carlo Caterina Chiara Claudio Davide Domenico Edoardo
    Eleonora Elia Emanuele Enrico Fabrizio Federica Filippo Francesco Gaia Giacomo Gianluca Gianni Giorgio Giovanna Giovanni Giuseppe
    Giulia Giulio Ilaria Matteo Massimo Mattia Michela Michele Nicola Paolo Paola Pietro Riccardo Simone Stefano Tommaso Valerio Vincenzo
    Vittoria Agata Alessia Antonella Dario Elisabetta Emanuela Fausto Felice Flavia Franco Gaetano Giada Gianfranco Grazia Guido Luigi
    Maurizio Mauro Nicolò Patrizia Raffaele Renato Salvatore Stefania Vittorio
    Aldo Antonino Arturo Benedetto Carmela Cesare Corrado Debora Donatella Elio Flavio Ginevra Gioia Giuliana Giuliano Jacopo Lidia Luciano
    Marcello Margherita Noemi Orlando Pasquale Roberta Sandro Serena Silvio Viola Vito
    Adilson Afonso Antônio Augusto Bárbara Bruna Catarina Cláudia Cristiano Davi Danilo Débora Diogo Elaine Emanuel Fernanda Flávia
    Guilherme Gustavo Henrique Igor João Joaquim Júlia Júlio Larissa Letícia Lívia Luís Luiz Luiza Mariana Mateus Matheus Murilo Natália
    Otávio Patrícia Paulo Rafaela Renan Thiago Tiago Vinícius Vitória Ailton Aldeir Andressa Aparecida Breno Cássia Cecília Cleiton Eliane
    Fabiana Fábio Geovana Heloisa Isabela Ísis Juliana Laís Livia Luana Manoel Márcia Maurício Rogério Sérgio Tatiana Vera Vinicius Vitor
    Wagner Wellington
    Andréia Bento Caio Carmelita Cláudio Edson Emília Érica Fabrício Flávio Gabrielle Geraldo Gilberto Heloísa Josué Luan Luciana Lúcia
    Márcio Mário Marisa Milena Mônica Nádia Nelson Nilo Priscila Robson Sônia Tânia Valéria Yasmin
    Aafke Aart Adriaan Anouk Arjan Arjen Bas Bart Bram Britt Casper Daan Daniël Eef Eline Femke Fien Fleur Floor Geert Gert Gijs Guus
    Hanneke Henk Iris Jeroen Joost Joris Kees Koen Lieke Luuk Maarten Maaike Mees Merel Milan Niels Nienke Noor Pieter Pim Rick Roos Ruben
    Sanne Saskia Sem Tess Thijs Willem Wouter Ad Ali Annemiek Arie Bert Bo Coen Cornelis Diederik Dijk Dolf Els Floris Frans Freek Gerard
    Harm Jaap Jelle Joep Johan Jolanda Jos Klaas Lynn Martijn Stan Stef
    Berend Bob Cas Dani Dorien Esmee Ferre Gerrit Hidde Isa Jop Karel Linde Marieke Marije Marjolein Mats Matthijs Monique Olaf Paulien
    Rens Romy Saar Sander Suzan Teun Ties Vince Wilma Yara
    أحمد محمد محمود علي حسن حسين خالد عبدالله عبد عبدالرحمن عبدالعزيز عمر عثمان يوسف ياسر مصطفى إبراهيم ابراهيم كريم وليد فادي طارق ياسين
    يحيى أيمن أمير باسل سامي سامر رامي زياد زيد معاذ أنس عمرو هاني نبيل مازن فهد فيصل راشد ناصر سعيد سالم حمد سعود سلطان عادل فؤاد سامح
    صلاح رائد فارس مالك لؤي حمزة مروان عصام إياد إيهاب بلال حسان شادي هيثم نادر عمار عدنان جاسم عيسى موسى آدم جمال كمال رضا عاصم سمير سهيل
    أيوب حسام نائل سليم سيف مؤمن منير وائل زكريا حاتم غسان مهند مراد غيث ماجد قاسم بشار منصور فواز ربيع عباس صابر أنور رشيد فريد شريف توفيق
    رفيق أسامة عزيز عبدالعليم رامز هاشم احمد امين اسماعيل امير اسامة ايمن اياد ادم امل ايمان اسماء الاء ريهام آمنة شذى خلود خليل ادهم
    عبدالرحيم عبدالمجيد عبدالملك عبدالهادي عبدالحميد عبدالفتاح عبداللطيف عبدالاله نواف سعد طلال بدر عزام راكان إسماعيل معتصم ضياء نجيب
    حذيفة علاء صفوان مشعل فوزي فاطمه عارف حيدر جواد هلال فاطمة شيماء شيرين شروق ميرنا لميس بتول آية فرح يمنى سندس سما بسنت لارا جود ناديا
    نجود منيرة لطيفة رابحة وعد آسية ولاء
    عائشة مريم سارة ساره نور نورة نورا ليلى سلمى سعاد لينا ريم ليان ياسمين رنا دينا هند زينب إيمان منى هدى مها هالة أمل سمر سمية سوسن هبة
    زهراء خديجة أسماء رقية بسمة رشا عبير روان رانيا يارا آلاء دعاء وفاء زهرة ندى نادين حنان أحلام جنى غادة نهى لبنى لمى ربى نجلاء ميساء
    منال مروة هاجر رغد سنا لجين صفاء سحر رحمة بيان ميس ملك حلا ملاك سلوى داليا إسراء ديمة نجوى رباب حنين سجى نسرين ميسون جيهان عفاف ميسم
    أمينة عالية هناء جميلة
    דוד משה יוסף דניאל יעקב אברהם ישראל יצחק אורי חיים אריאל איתן אליהו יונתן איתי רועי נועם אבי יובל יאיר אדם עומר עידן עידו ליאור עמית
    נדב יואב אייל שי רון רוני גיא אמיר דן גל מאיר אלון אלי אסף אופיר תומר דביר אור אלעד דניאלי יוסי אריה אלכס אליאב אופק עוז אדר אלישע
    יהודה שמואל שחר ארז עומרי יהונתן עדי זאב קובי טל מתן יגאל גלעד ניר בר רפאל יניב נבו אבנר מנחם איתמר שקד איילון אלכסנדר שאול דור ארנון
    חגי נתן רן כפיר ניב עופר יהושע אביב אביגדור אביחי אדיר אהרון אורן אוריה אורית אילון אילן אליה אלמוג אסתי אושר אסתר אריק אשר בועז בני
    בנימין בתיה ברוך גדי גבריאל גיורא דורון דלית דניאלה דרור הדסה הילה הלל ורד זהבה חן חני טלי טליה יוני יואל יסמין ירון כרמל לאה לילי
    לינוי מאור מירי מלאכי מנשה ניצה נתי סיון סמדר עדן עמוס עמנואל ענבל ערן צביקה צחי רמי רעות שושנה שיר שירן שמעון שרון
    שרה רחל מרים נועה תמר מאיה יעל דנה מיכל שירה שירי רבקה אמה ליה נטע אלה אביגיל רות נעמה חנה חוה גלי מור לילך עינב ענת שני הדר אפרת לירון
    רינה דפנה אדוה נעמי נוגה נורית דבורה קרן רותם מיקה יפעת יערה אופירה מיכאלה אילנה יוכבד ליאת מלי דליה ספיר ניצן תהל גילה גאיה ברכה אורלי
    הדס יפה גלית שירלי מורן תמרה ליטל מירב אביטל נויה ליהי
    """)

    // These words also have common uses as verbs, nouns or dates.
    static let ambiguous = words("""
    a an al am art august ben bea bill carol can cat chase christ christian claire clay dan dawn die drew el elle ever faith fern finn floor flower frank grace grant guy has he her hope iris it jack jean job joe john joy june kit lee leo les lily live love luc luca mad mar march mark martin max may mike miles moon nick no olive oscar page paul peter pink ray read robin rock rose ruby sam sandy sky star summer sue sunny taylor ted tom van will winter
    belle bien bon beau cher chere chère jour lundi mardi mai juin mars qui que suis un une vous moi la le les des on son au
    ab am auch bei das dem den der die ein eine er es hat herr ihr im in ist ja kann man mein mit nach sie tag und von vor wer wir
    alma amor bien buena buenos como da de del dia día do ella este esta flor hoy la lo los luz marca mi no para por que rosa sin sol una vera via vino vita
    agora boa bom casa como da das de dia em esta linda meu na novo para quero rei se sem uma vai
    bas bel ben daan dan de een het ik jan je maar met mij ons op roos van voor wat we wij zijn
    جميل حسن سعيد نور أمل فرح ورد ملك بيان هدى شارع علي אור טל גל בר שני יום חן יפה חיים שלום
    """)
}
